# FastLink.ps1 (VARIANTE ProcessStartInfo) - Menu tray con collegamenti (VNC/RETE/VARIE)
# In questa variante i target a CONSOLE vengono avviati con ProcessStartInfo
# (non bloccante); i target GUI restano sull'operatore '&'. Vedi nota [NON-BLOCKING] in coda.
# Esecuzione consigliata (PowerShell 5.1, STA, finestra nascosta):
# "C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File "C:\Scripts\FastLink.ps1"

# === Percorsi relativi alla directory dello script ===
$ScriptDir     = Split-Path -Parent $MyInvocation.MyCommand.Path
$LogPath       = Join-Path $ScriptDir "FastLink.log"
$LinksJsonPath = Join-Path $ScriptDir "elenco_link.json"
$Version	   = "1.7"

# === Costanti ===
$LogMaxBytes        = 1MB
# [FIX F] Cambiato da 'Global\' a 'Local\': il prefisso Global richiede
# il privilegio "Create global objects" che non sempre e disponibile per
# gli account utente standard avviati dal Task Scheduler. Local\ rende il
# mutex unico per-sessione/per-utente, che e esattamente lo scope desiderato
# per un'app tray (vogliamo una sola istanza per utente, non per macchina).
$MutexName          = "Local\FastLinkTraySingleton_fastlink_psi"
$DefaultDriveLetters = @("D","E","F","G","H","I","J","K","L","M","N","O","P","Q","R","S","T","U","V","W","X","Y","Z")

# === Log di diagnostica con rotazione ===
# [FIX #1] Definita PRIMA del blocco di rimappatura drive che la utilizza
function Write-Log {
    param([string]$Message)

    $maxRetries = 5
    $delayMs    = 120

    for ($i = 0; $i -lt $maxRetries; $i++) {
        try {
            $dir = Split-Path $LogPath
            if ($dir -and -not (Test-Path $dir)) {
                New-Item -ItemType Directory -Path $dir -Force | Out-Null
            }

            # Rotazione: se il file supera $LogMaxBytes, lo azzera
            if ((Test-Path $LogPath) -and (Get-Item $LogPath).Length -gt $LogMaxBytes) {
                [System.IO.File]::WriteAllText($LogPath, '', [System.Text.Encoding]::UTF8)
            }

            $fs = [System.IO.File]::Open(
                $LogPath,
                [System.IO.FileMode]::OpenOrCreate,
                [System.IO.FileAccess]::ReadWrite,
                [System.IO.FileShare]::ReadWrite
            )

            # Un solo try/finally: $fs sempre chiuso una volta sola
            try {
                $fs.Seek(0, [System.IO.SeekOrigin]::End) | Out-Null
                $sw = New-Object System.IO.StreamWriter($fs, [System.Text.Encoding]::UTF8, 1024, $true)
                $line = "[{0}] {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
                $sw.WriteLine($line)
                $sw.Flush()
                $sw.Dispose()   # chiude solo lo StreamWriter
            }
            finally {
                $fs.Dispose()   # chiude il FileStream (una volta sola)
            }

            break   # scrittura riuscita: esci dal loop
        }
        catch {
            if ($i -lt ($maxRetries - 1)) {
                Start-Sleep -Milliseconds $delayMs
            }
            # All'ultimo tentativo ignora l'errore silenziosamente
        }
    }
}

# === Ripristino unita di rete non visibili al token del Task Scheduler ===
# [FIX #1] Spostato DOPO la definizione di Write-Log
# [FIX G] Usiamo [System.IO.DriveInfo]::GetDrives() invece di Test-Path:
# Test-Path "G:\" su un drive registrato ma con server irraggiungibile puo
# bloccare l'avvio per 30-60 secondi (timeout SMB). DriveInfo e una chiamata
# locale a Win32 che non fa I/O di rete e ritorna istantaneamente.
$drivesToCheck = @("G")  # aggiungere altri drive se necessario

# Snapshot delle lettere drive registrate (es. "C", "D", "G", ...)
$registeredDriveLetters = [System.IO.DriveInfo]::GetDrives() |
    ForEach-Object { $_.Name.Substring(0,1) }

foreach ($letter in $drivesToCheck) {
    if ($registeredDriveLetters -notcontains $letter) {
        # Drive non registrato: leggi il path UNC dal registro dell'utente corrente
        $regKey = "HKCU:\Network\$letter"
        if (Test-Path $regKey) {
            $unc = (Get-ItemProperty $regKey).RemotePath
            if ($unc) {
                Write-Log "Drive $letter`: non visibile, rimappo su $unc"
                $result = & net use "$letter`:" $unc /PERSISTENT:NO 2>&1
                Write-Log "net use result: $result"
            }
        } else {
            Write-Log "Drive $letter`: non trovato nemmeno in HKCU:\Network"
        }
    }
}


# Carica Windows Forms/Drawing
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# === Single instance (evita copie multiple) ===
$createdNew   = $false
$global:mutex = New-Object System.Threading.Mutex($false, $MutexName, [ref]$createdNew)


Write-Log "===== FastLink v$Version avviato ====="
Write-Log "SessionID: $([System.Diagnostics.Process]::GetCurrentProcess().SessionId)"
Write-Log "Username: $env:USERNAME"
# [FIX G] Anche qui DriveInfo non-bloccante invece di Test-Path
Write-Log "G: registered: $($registeredDriveLetters -contains 'G')"
Write-Log "LogonType token: $([System.Security.Principal.WindowsIdentity]::GetCurrent().ImpersonationLevel)"
net use 2>&1 | ForEach-Object { Write-Log "net use: $_" }



if (-not $createdNew) {
    exit 0
}

# [FIX #4] Acquisizione effettiva del mutex.
# Il costruttore con initiallyOwned=$false NON acquisisce il mutex: senza
# WaitOne(), ogni successivo ReleaseMutex() lancia ApplicationException
# ("Object synchronization method was called from an unsynchronized block of code").
$global:mutexAcquired = $false
try {
    if ($global:mutex.WaitOne(0)) {
        $global:mutexAcquired = $true
    }
} catch {
    Write-Log "Mutex.WaitOne fallito: $($_.Exception.Message)"
}

# Flag per evitare il doppio rilascio del mutex
$global:mutexReleased = $false

# [EXIT-LOG] Causa di uscita dell'applicazione.
# Viene valorizzata nei vari punti di terminazione (click su Esci, eccezione
# sul thread UI, eccezione fatale di dominio) e infine loggata nel blocco
# finally attorno ad Application.Run(). Se a fine vita risulta ancora $null
# significa che il processo NON e uscito da un percorso previsto dal codice:
# tipicamente e stato terminato dall'esterno (es. Utilita di pianificazione,
# arresto sessione, Task Manager) oppure da un crash nativo non gestito.
$script:exitReason = $null

function Invoke-ReleaseMutex {
    if (-not $global:mutexReleased) {
        # [FIX #4] Rilascia solo se davvero acquisito da questo thread
        try {
            if ($global:mutexAcquired) {
                $global:mutex.ReleaseMutex()
            }
        } catch {}
        $global:mutexReleased = $true
    }
}

# [FIX H] Rimosso Register-EngineEvent -SourceIdentifier PowerShell.Exiting:
# girava in un runspace separato e poteva non avere accesso alla funzione
# Invoke-ReleaseMutex definita nello scope dello script (pattern fragile).
# Il cleanup e ora gestito dal blocco finally attorno a Application.Run(),
# garantito ad ogni uscita normale dell'app.

# === Crea un JSON di esempio se mancante ===
# Le sezioni vengono lette dinamicamente dal JSON: aggiungerne di nuove non richiede modifiche allo script.
if (-not (Test-Path $LinksJsonPath)) {
    $sampleObj = [ordered]@{
        VNC = @(
            @{ Name = 'TH_192.168.100.14_HMI'; RunPrg = 'C:\\Program Files\\uvnc bvba\\UltraVNC\\vncviewer.exe -connect 192.168.100.14 -password gima' },
            @{ Name = 'TC_192.168.100.42_HMI'; RunPrg = 'C:\\Program Files\\uvnc bvba\\UltraVNC\\vncviewer.exe -connect 192.168.100.42 -password gima' },
            @{ Name = 'TW_192.168.100.38_HMI'; RunPrg = 'C:\\Program Files\\uvnc bvba\\UltraVNC\\vncviewer.exe -connect 192.168.100.38 -password gima' }
        )
        RETE = @(
            @{ Name = 'SW Unico'; Path = '\\\\IMA5SP24\\Ima-Industries\\GimaTT\\GimaTT UTE\\Riservata_Ute\\UteNew\\_LINEE\\SW_UNICO'  },
            @{ Name = 'Documenti Team';     Path = '\\\\srv-files\\team'   }
        )
        VARIE = @(
            @{ Name = 'Cartella personale'; Path = 'C:\\Users\\%USERNAME%'           },
            @{ Name = 'Download';           Path = 'C:\\Users\\%USERNAME%\\Downloads' },
            @{ Name = 'Documents';           Path = 'C:\\Users\\%USERNAME%\\Documents' }
        )
    } | ConvertTo-Json -Depth 6

    New-Item -ItemType File -Path $LinksJsonPath -Force | Out-Null
    Set-Content -Path $LinksJsonPath -Value $sampleObj -Encoding UTF8
}

# [FIX I] Variabile script-scope per comunicare l'errore di lettura JSON
# da Get-Links a Update-Menu, evitando MessageBox modali durante il refresh.
$script:lastLinksError = $null

# === Carica e restituisce il contenuto del JSON ===
function Get-Links {
    $script:lastLinksError = $null
    try {
        Write-Log "Carico links da $LinksJsonPath"

        if (-not (Test-Path $LinksJsonPath)) {
            $script:lastLinksError = "File JSON non trovato: $LinksJsonPath"
            Write-Log $script:lastLinksError
            return [pscustomobject]@{}
        }

#        $raw  = Get-Content -Path $LinksJsonPath -Raw -ErrorAction Stop
		$raw = [System.IO.File]::ReadAllText($LinksJsonPath, [System.Text.Encoding]::UTF8)
        $json = $raw | ConvertFrom-Json -ErrorAction Stop

        # Compatibilita con vecchio formato array → sezione RETE
        if ($json -is [System.Array]) {
            return [pscustomobject]@{ RETE = $json }
        }

        return $json
    }
    catch {
        # [FIX I] Niente piu MessageBox modale qui: l'errore viene mostrato
        # nel menu come item disabilitato da Update-Menu. Era problematico
        # mostrare un dialog modale durante la ricostruzione del menu, soprattutto
        # se chiamato dal click "Aggiorna elenco" (UX confusa + stati anomali).
        $script:lastLinksError = $_.Exception.Message
        Write-Log "Errore Get-Links: $($_.Exception.Message)"
        return [pscustomobject]@{}   # tipo coerente con il caso normale
    }
}


# === [NON-BLOCKING] Rileva se un eseguibile PE e' a console (subsystem CUI) ===
# Legge il campo Subsystem dell'optional header del file PE:
#   2 = GUI     (IMAGE_SUBSYSTEM_WINDOWS_GUI) -> '&' ritorna subito (non bloccante)
#   3 = console (IMAGE_SUBSYSTEM_WINDOWS_CUI) -> '&' attende (bloccherebbe la UI)
# Ritorna $true (console), $false (GUI) oppure $null (non determinabile / non-PE).
function Test-ConsoleSubsystem {
    param([string]$ExePath)
    try {
        if ([string]::IsNullOrWhiteSpace($ExePath)) { return $null }
        if (-not (Test-Path -LiteralPath $ExePath -PathType Leaf)) { return $null }
        $fs = [System.IO.File]::Open($ExePath, [System.IO.FileMode]::Open,
                                     [System.IO.FileAccess]::Read,
                                     [System.IO.FileShare]::ReadWrite)
        try {
            if ($fs.Length -lt 64) { return $null }
            $br = New-Object System.IO.BinaryReader($fs)
            $fs.Position = 0
            if ($br.ReadUInt16() -ne 0x5A4D) { return $null }     # firma 'MZ'
            $fs.Position = 0x3C
            $peOff = $br.ReadInt32()                               # e_lfanew
            if ($peOff -le 0 -or ($peOff + 94) -gt $fs.Length) { return $null }
            $fs.Position = $peOff
            if ($br.ReadUInt32() -ne 0x00004550) { return $null }  # firma 'PE\0\0'
            # Subsystem @ optionalHeader+68 = peOff + 4(firma) + 20(COFF header) + 68
            $fs.Position = $peOff + 92
            $subsystem = $br.ReadUInt16()
            return ($subsystem -eq 3)
        }
        finally { $fs.Dispose() }
    }
    catch {
        Write-Log "Test-ConsoleSubsystem errore su '$ExePath': $($_.Exception.Message)"
        return $null
    }
}

# === [NON-BLOCKING] Avvia il target scegliendo il metodo adeguato ===
# - Target a CONSOLE  -> ProcessStartInfo + UseShellExecute (detached, non bloccante)
# - Target GUI / ignoto -> operatore '&' (fedele negli argomenti, gia' non bloccante per GUI)
function Start-EntryProcess {
    param(
        [string]$Exe,
        [string]$ArgLine
    )

    # Estensione del target (senza punto, minuscola)
    $ext = ''
    try { $ext = ([System.IO.Path]::GetExtension($Exe)).TrimStart('.').ToLowerInvariant() } catch {}

    # Script/comandi che girano sempre in console (con '&' bloccherebbero la UI)
    $consoleScriptExts = @('bat','cmd')

    $isConsole = $false
    if ($ext -eq 'exe' -or $ext -eq 'com') {
        $sub = Test-ConsoleSubsystem -ExePath $Exe
        if ($sub -eq $true) { $isConsole = $true }   # $null o GUI -> trattato come non-console
    }
    elseif ($consoleScriptExts -contains $ext) {
        $isConsole = $true
    }

    if ($isConsole) {
        # Target a CONSOLE: avvio detached e NON bloccante.
        Write-Log " Target a console ('$ext') -> ProcessStartInfo (non bloccante)"
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName        = $Exe
        $psi.Arguments       = $ArgLine     # verbatim: nessun re-quoting (come '&')
        $psi.UseShellExecute = $true        # processo indipendente, Start() ritorna subito
        try {
            $wd = Split-Path -LiteralPath $Exe -Parent
            if ($wd -and (Test-Path -LiteralPath $wd)) { $psi.WorkingDirectory = $wd }
        } catch {}
        [System.Diagnostics.Process]::Start($psi) | Out-Null
    }
    else {
        # Target GUI o non determinato: operatore '&'.
        Write-Log " Target GUI/non-console ('$ext') -> operatore '&'"
        $argArray = [regex]::Matches($ArgLine, '(?:"[^"]*"|\S+)') |
                    ForEach-Object { $_.Value -replace '^"|"$', '' }
        & $Exe @argArray
    }
}

# === Esegue la voce (Path o RunPrg) ===
function Invoke-Entry {
    param($Entry)

    if ($null -eq $Entry) {
        Write-Log "Invoke-Entry: entry null"
        return
    }

    try {
        $path    = if (-not [string]::IsNullOrWhiteSpace([string]$Entry.Path))   { [Environment]::ExpandEnvironmentVariables([string]$Entry.Path)   } else { $null }
        $runSpec = if (-not [string]::IsNullOrWhiteSpace([string]$Entry.RunPrg)) { [Environment]::ExpandEnvironmentVariables([string]$Entry.RunPrg) } else { $null }

        if ($path) {
            Write-Log "Apro Path: $path"
            if ($path -match '^(?i)(http|https)://') {
                Start-Process $path
            }
            else {
                #Start-Process explorer.exe $path
				#Start-Process explorer.exe -ArgumentList "`"$path`""
				Start-Process -FilePath "explorer.exe" -ArgumentList $path
            }
            return
        }

        if ($runSpec) {
            Write-Log "Eseguo RunPrg: $runSpec"

            # --- Estrai exe e argomenti ---
            # Caso A: percorso tra virgolette  →  "C:\Prog Files\app.exe" -arg1 val1

            # [FIX #2] Rinominato $args (variabile automatica di PowerShell!) in $argLine
            # NB: il FIX #3 (sostituzione di '&' con Start-Process) e stato ANNULLATO
            # perche rompeva l'esecuzione dei programmi. Si torna al metodo originale.
            $exe     = $null
            $argLine = ''

			# Estensioni eseguibili comuni
			$executableExtensions = 'exe|com|bat|cmd|ps1|vbs|wsf|msi|msc|cpl|scr|pif|jar|py|rb|sh'

			# Regex: estrae il percorso (anche con spazi, tra virgolette o fino all estensione)
			if ($runSpec -match '^"([^"]+)"\s*(.*)$') {
				$exe     = $matches[1]
				$argLine = $matches[2]
			} elseif ($runSpec -match "^(.*?\.(?:$executableExtensions))\s*(.*)$") {
				$exe     = $matches[1]
				$argLine = $matches[2]
			} else {
				$exe     = $runSpec
				$argLine = ""
			}
			Write-Log " Ho trovato → Exe='$exe'  Args='$argLine'"

            try {
				# [NON-BLOCKING] Avvio differenziato per tipo di eseguibile:
				#   - CONSOLE (PE subsystem=3, oppure .bat/.cmd) -> ProcessStartInfo (non bloccante)
				#   - GUI o tipo non determinato -> operatore '&' (fedele, gia' non bloccante per GUI)
				Start-EntryProcess -Exe $exe -ArgLine $argLine
				}

            catch {
                Write-Log "  Errore lancio: $($_.Exception.Message)"
                [System.Windows.Forms.MessageBox]::Show(
                    "Impossibile avviare:`n$runSpec`n`n$($_.Exception.Message)",
                    "FastLink - Errore",
                    [System.Windows.Forms.MessageBoxButtons]::OK,
                    [System.Windows.Forms.MessageBoxIcon]::Error
                ) | Out-Null
            }
            return
        }

        Write-Log "Voce non valida: mancano Path e RunPrg (Name='$($Entry.Name)')"
    }
    catch {
        Write-Log "Errore Invoke-Entry: $($_.Exception.Message)"
        [System.Windows.Forms.MessageBox]::Show(
            "Errore nell'esecuzione:`n$($_.Exception.Message)",
            "FastLink - Errore",
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Error
        ) | Out-Null
    }
}

# === Mappa un percorso di rete come unita locale ===
function Add-MappedDrive {
    param([string]$Path)

    try {
        Write-Log "Mappa richiesta per: $Path"

        $used = Get-PSDrive -PSProvider FileSystem | Select-Object -ExpandProperty Name
        $free = $DefaultDriveLetters | Where-Object { $used -notcontains $_ }

        if (-not $free) {
            [System.Windows.Forms.MessageBox]::Show(
                "Nessuna lettera disponibile tra: $($DefaultDriveLetters -join ', ')",
                "FastLink",
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Warning
            ) | Out-Null
            return
        }

        # Form di selezione lettera + opzione persistente
        $form             = New-Object System.Windows.Forms.Form
        $form.Text        = "Mappa come unita"
        $form.StartPosition = 'CenterScreen'
        $form.Size        = New-Object System.Drawing.Size(340, 200)
        $form.TopMost     = $true
        $form.FormBorderStyle = 'FixedDialog'
        $form.MaximizeBox = $false

        $label            = New-Object System.Windows.Forms.Label
        $label.Text       = "Scegli la lettera per:`n$Path"
        $label.AutoSize   = $true
        $label.Location   = '10,10'
        $form.Controls.Add($label)

        $combo            = New-Object System.Windows.Forms.ComboBox
        $combo.Location   = '10,55'
        $combo.Width      = 300
        $combo.DropDownStyle = 'DropDownList'
        $combo.Items.AddRange($free)
        $combo.SelectedIndex = 0
        $form.Controls.Add($combo)

        $chkPersist       = New-Object System.Windows.Forms.CheckBox
        $chkPersist.Text  = "Connessione persistente"
        $chkPersist.Checked = $true
        $chkPersist.Location = '10,90'
        $chkPersist.AutoSize = $true
        $form.Controls.Add($chkPersist)

        $okBtn            = New-Object System.Windows.Forms.Button
        $okBtn.Text       = "OK"
        $okBtn.Location   = '140,130'
        $okBtn.Add_Click({ $form.Tag = @{ Letter = $combo.SelectedItem; Persist = $chkPersist.Checked }; $form.Close() })
        $form.Controls.Add($okBtn)

        $cancelBtn        = New-Object System.Windows.Forms.Button
        $cancelBtn.Text   = "Annulla"
        $cancelBtn.Location = '225,130'
        $cancelBtn.Add_Click({ $form.Tag = $null; $form.Close() })
        $form.Controls.Add($cancelBtn)

        $form.ShowDialog() | Out-Null

        $result = $form.Tag
        # [FIX E] Dispose esplicito del form per liberare handle GDI/Win32.
        # ShowDialog() chiama Close() ma NON Dispose(): senza questo, ad ogni
        # apertura del dialog si accumulano risorse non gestite.
        try { $form.Dispose() } catch {}
        if (-not $result) { return }

        $letter  = $result.Letter
        $persist = if ($result.Persist) { "YES" } else { "NO" }
        # [FIX A] $Path quotato: i path UNC con spazi (es. "\\server\Share Name")
        # altrimenti vengono spezzati da cmd /c e net use riceve argomenti errati.
        $cmd     = "net use $letter`: `"$Path`" /PERSISTENT:$persist"

        Write-Log "Eseguo: $cmd"
        $proc = Start-Process cmd.exe "/c $cmd" -WindowStyle Hidden -PassThru

        # [FIX B] Verifica che Start-Process abbia restituito un Process valido.
        # In rari casi (es. cmd.exe non trovato, policy AppLocker) -PassThru puo
        # restituire $null e $proc.WaitForExit() lancerebbe NullReferenceException.
        if ($null -eq $proc) {
            Write-Log "Start-Process non ha restituito un Process valido per: $cmd"
            [System.Windows.Forms.MessageBox]::Show(
                "Impossibile avviare cmd.exe per la mappatura.",
                "FastLink - Errore",
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Error
            ) | Out-Null
            return
        }

        # [FIX #7] WaitForExit con timeout (30s): se lo share e offline o il DC
        # non risponde, prima il thread del message loop restava bloccato per
        # minuti. Ora termina forzatamente il processo dopo il timeout.
        if (-not $proc.WaitForExit(30000)) {
            try { $proc.Kill() } catch {}
            Write-Log "Timeout net use per $Path"
            [System.Windows.Forms.MessageBox]::Show(
                "Timeout durante la mappatura di $letter`: su $Path",
                "FastLink - Errore",
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Error
            ) | Out-Null
            return
        }

        if ($proc.ExitCode -eq 0) {
            [System.Windows.Forms.MessageBox]::Show(
                "Mappata $letter`: su $Path",
                "FastLink",
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Information
            ) | Out-Null
        }
        else {
            [System.Windows.Forms.MessageBox]::Show(
                "Impossibile mappare $letter`: su $Path (codice $($proc.ExitCode))",
                "FastLink - Errore",
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Error
            ) | Out-Null
        }
    }
    catch {
        Write-Log "Errore Add-MappedDrive: $($_.Exception.Message)"
        [System.Windows.Forms.MessageBox]::Show(
            "Errore nella mappatura: $($_.Exception.Message)",
            "FastLink - Errore",
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Error
        ) | Out-Null
    }
}

# === Costruisce il sottomenu per una sezione ===
function New-SectionMenu {
    param(
        [string]$SectionName,
        $SectionEntries
    )

    $menu      = New-Object System.Windows.Forms.ToolStripMenuItem
    $menu.Text = $SectionName

    foreach ($l in $SectionEntries) {

        # Controllo esistenza proprieta tramite PSObject (piu efficiente di Get-Member in ciclo)
        $propNames = $l.PSObject.Properties.Name
        $hasPath   = ($propNames -contains 'Path')   -and -not [string]::IsNullOrWhiteSpace($l.Path)
        $hasRun    = ($propNames -contains 'RunPrg') -and -not [string]::IsNullOrWhiteSpace($l.RunPrg)
        $hasName   = ($propNames -contains 'Name')   -and -not [string]::IsNullOrWhiteSpace($l.Name)

        Write-Log "Voce: Name='$($l.Name)', Path='$($l.Path)', RunPrg='$($l.RunPrg)'"

        if (-not $hasName -or (-not $hasPath -and -not $hasRun)) {
            Write-Log "Voce scartata: Name='$($l.Name)', Path='$($l.Path)', RunPrg='$($l.RunPrg)'"
            continue
        }

        # Snapshot stabile della voce per le closure degli event handler
        $entryObj = [pscustomobject]@{
            Name   = [string]$l.Name
            Path   = [string]$l.Path
            RunPrg = [string]$l.RunPrg
        }

        $submenu      = New-Object System.Windows.Forms.ToolStripMenuItem
        $submenu.Text = [string]$l.Name
        $submenu.Tag  = $entryObj

        # [FIX #6] try/catch in tutti gli event handler:
        # un'eccezione non gestita in un evento Windows Forms termina il
        # message loop e fa "scomparire" l'app dopo un po' di tempo.
        $submenu.Add_Click({
            param($sender, $e)
            try {
                Invoke-Entry $sender.Tag
            } catch {
                Write-Log "Errore submenu Click: $($_.Exception.Message)"
            }
        })

        # Sottovoco "Apri" / "Esegui"
        $openItem      = New-Object System.Windows.Forms.ToolStripMenuItem
        $openItem.Text = if ($hasRun -and -not $hasPath) { "Esegui" } else { "Apri" }
        $openItem.Tag  = $entryObj
        # [FIX #6]
        $openItem.Add_Click({
            param($sender, $e)
            try {
                Invoke-Entry $sender.Tag
            } catch {
                Write-Log "Errore openItem Click: $($_.Exception.Message)"
            }
        })
        $submenu.DropDownItems.Add($openItem) | Out-Null

        # Sottovoce "Mappa come unita" solo per la sezione RETE con Path
        if ($SectionName -eq "RETE" -and $hasPath) {
            $mapItem      = New-Object System.Windows.Forms.ToolStripMenuItem
            $mapItem.Text = "Mappa come unita..."
            $mapItem.Tag  = [string]$l.Path
            # [FIX #6]
            $mapItem.Add_Click({
                param($sender, $e)
                try {
                    Add-MappedDrive $sender.Tag
                } catch {
                    Write-Log "Errore mapItem Click: $($_.Exception.Message)"
                }
            })
            $submenu.DropDownItems.Add($mapItem) | Out-Null
        }

        $menu.DropDownItems.Add($submenu) | Out-Null
    }

    return $menu
}

# === Ricostruisce l'intero menu contestuale ===
function Update-Menu {
    try {
        Write-Log "Ricostruisco menu"

        # [FIX D] Dispose esplicito dei ToolStripItem precedenti prima di Clear().
        # Items.Clear() rimuove solo i riferimenti dalla collezione ma NON dispone
        # gli oggetti: i menu item vecchi mantengono event handler agganciati,
        # Tag con riferimenti e handle GDI. Senza questo, ogni "Aggiorna elenco"
        # accumula risorse - leak misurabile su una sessione lunga.
        # NB: il dispose di un ToolStripMenuItem padre dispone anche i suoi
        # DropDownItems, quindi non serve discendere ricorsivamente.
        # @($context.Items) crea uno snapshot per evitare modifiche concorrenti.
        foreach ($oldItem in @($context.Items)) {
            if ($oldItem -is [System.Windows.Forms.ToolStripItem]) {
                try { $oldItem.Dispose() } catch {}
            }
        }
        $context.Items.Clear()

        $links         = Get-Links
        $sectionsAdded = 0

        # Iterazione dinamica su tutte le sezioni presenti nel JSON (nessuna lista hardcoded)
        foreach ($prop in $links.PSObject.Properties) {
            if ($prop.Value -and ($prop.Value | Measure-Object).Count -gt 0) {
                $menu = New-SectionMenu -SectionName $prop.Name -SectionEntries $prop.Value
                $context.Items.Add($menu) | Out-Null
                $sectionsAdded++
            }
        }

        if ($sectionsAdded -eq 0) {
            $emptyItem         = New-Object System.Windows.Forms.ToolStripMenuItem
            $emptyItem.Text    = "Nessun collegamento (controlla elenco_link.json)"
            $emptyItem.Enabled = $false
            $context.Items.Add($emptyItem) | Out-Null
        }

        # [FIX I] Se Get-Links ha registrato un errore, mostralo come item
        # disabilitato nel menu (al posto del vecchio MessageBox modale).
        if ($script:lastLinksError) {
            if ($context.Items.Count -gt 0) {
                $context.Items.Add('-') | Out-Null
            }
            $errItem         = New-Object System.Windows.Forms.ToolStripMenuItem
            # Tronca a 100 char per non avere voci di menu chilometriche
            $errMsg = $script:lastLinksError
            if ($errMsg.Length -gt 100) { $errMsg = $errMsg.Substring(0, 97) + '...' }
            $errItem.Text    = "Errore JSON: $errMsg"
            $errItem.Enabled = $false
            $context.Items.Add($errItem) | Out-Null
        }
    }
    catch {
        Write-Log "Errore Update-Menu: $($_.Exception.Message)"
    }
}

# === UI Tray ===
[System.Windows.Forms.Application]::EnableVisualStyles()

# [FIX #1] Gestori globali delle eccezioni.
# Tutti gli event handler scritti nello script sono gia protetti da try/catch
# (FIX #6), ma esistono percorsi che girano sul message loop FUORI dai nostri
# try/catch e che, se lanciano un'eccezione, terminano il processo in modo
# silenzioso (l'app "sparisce" dopo ore di attivita). Esempi:
#   - la Invoke() via reflection di ShowContextMenu;
#   - la ri-creazione automatica dell'icona quando Explorer.exe si riavvia
#     (messaggio interno TaskbarCreated gestito da NotifyIcon);
#   - callback interni di rendering di menu/balloon.
# Con CatchException + ThreadException l'eccezione sul thread UI viene loggata
# e l'app CONTINUA a girare invece di morire. AppDomain.UnhandledException
# cattura invece gli errori fatali non recuperabili (li logghiamo prima che il
# processo termini, cosi la causa resta tracciata).
try {
    [System.Windows.Forms.Application]::SetUnhandledExceptionMode(
        [System.Windows.Forms.UnhandledExceptionMode]::CatchException)

    [System.Windows.Forms.Application]::add_ThreadException({
        param($s, $e)
        try { Write-Log "ThreadException (UI, recuperata): $($e.Exception)" } catch {}
    })

    [System.AppDomain]::CurrentDomain.add_UnhandledException({
        param($s, $e)
        try {
            $ex = $e.ExceptionObject
            $script:exitReason = "Eccezione fatale non gestita (AppDomain): $ex"
            Write-Log "UnhandledException (FATALE, IsTerminating=$($e.IsTerminating)): $ex"
        } catch {}
    })
}
catch {
    Write-Log "Impossibile registrare i gestori globali delle eccezioni: $($_.Exception.Message)"
}

$notifyIcon = New-Object System.Windows.Forms.NotifyIcon
$icoPath = Join-Path $ScriptDir "fastlink.ico"

# [FIX M] Salviamo l'Icon in una variabile dedicata per poterla disporre
# esplicitamente a fine vita. NotifyIcon.Dispose() NON dispone l'Icon
# associata: senza dispose esplicito, l'handle GDI resta finche il processo
# termina. Per un'app long-running e prassi corretta liberarla.
# (Le SystemIcons sono shared/static e non vanno disposte.)
$script:loadedIcon = $null

if (Test-Path $icoPath) {
    $script:loadedIcon = New-Object System.Drawing.Icon($icoPath)
    $notifyIcon.Icon = $script:loadedIcon
} else {
    $notifyIcon.Icon = [System.Drawing.SystemIcons]::Information
}

#$notifyIcon.Icon = [System.Drawing.SystemIcons]::information
# [FIX K] Mostra la versione nel tooltip del tray (utile per sapere a colpo
# d'occhio quale build sta girando). Il limite del Text e 63 caratteri.
$notifyIcon.Text = "FastLink v$Version - Link rapidi"
$notifyIcon.Visible = $true

# Menu dei link (tasto sinistro)
$context = New-Object System.Windows.Forms.ContextMenuStrip

Update-Menu

# Menu di sistema (tasto destro): solo "Aggiorna elenco" ed "Esci"
$contextSystem = New-Object System.Windows.Forms.ContextMenuStrip

$refreshItemSys = New-Object System.Windows.Forms.ToolStripMenuItem
$refreshItemSys.Text = "Aggiorna elenco"
# [FIX #6]
$refreshItemSys.Add_Click({
    try {
        Update-Menu
    } catch {
        Write-Log "Errore refresh Click: $($_.Exception.Message)"
    }
})
$contextSystem.Items.Add($refreshItemSys) | Out-Null

# Voce "Modifica elenco link": apre elenco_link.json con l'editor associato di default.
# Start-Process sul file usa l'associazione utente di Windows (Notepad, Notepad++, VS Code, ecc.).
# Se l'associazione non e' configurata o fallisce, fallback automatico su notepad.exe.
$editLinksItemSys = New-Object System.Windows.Forms.ToolStripMenuItem
$editLinksItemSys.Text = "Modifica elenco link"
$editLinksItemSys.Add_Click({
    try {
        Write-Log "Apertura $LinksJsonPath con editor di testo di default"
        if (-not (Test-Path $LinksJsonPath)) {
            Write-Log "File JSON non trovato: $LinksJsonPath"
            [System.Windows.Forms.MessageBox]::Show(
                "File non trovato:`n$LinksJsonPath",
                "FastLink - Errore",
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Warning
            ) | Out-Null
            return
        }
        try {
            # Apre con il programma associato all'estensione .json nel sistema
            Start-Process -FilePath $LinksJsonPath -ErrorAction Stop
        } catch {
            # Fallback: nessuna associazione valida -> notepad.exe (sempre presente)
            Write-Log "Associazione default fallita ($($_.Exception.Message)), fallback su notepad.exe"
            Start-Process -FilePath "notepad.exe" -ArgumentList "`"$LinksJsonPath`""
        }
    } catch {
        Write-Log "Errore Modifica elenco link Click: $($_.Exception.Message)"
        [System.Windows.Forms.MessageBox]::Show(
            "Impossibile aprire il file:`n$($_.Exception.Message)",
            "FastLink - Errore",
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Error
        ) | Out-Null
    }
})
$contextSystem.Items.Add($editLinksItemSys) | Out-Null

$contextSystem.Items.Add('-') | Out-Null

$exitItemSys = New-Object System.Windows.Forms.ToolStripMenuItem
$exitItemSys.Text = "Esci"
# [FIX #6]
$exitItemSys.Add_Click({
    try {
        # [EXIT-LOG] Uscita volontaria dell'utente.
        $script:exitReason = "Click su 'Esci' (uscita volontaria dell'utente)"
        Write-Log "Uscita"
        $notifyIcon.Visible = $false
        $notifyIcon.Dispose()
        Invoke-ReleaseMutex
    } catch {
        Write-Log "Errore exit Click: $($_.Exception.Message)"
    }
    [System.Windows.Forms.Application]::Exit()
})
$contextSystem.Items.Add($exitItemSys) | Out-Null

# [FIX #5] Reflection del metodo NonPublic 'ShowContextMenu' con fallback.
# Se l'API interna non e disponibile (cambio di runtime, aggiornamento .NET)
# GetMethod restituisce $null e Invoke() lancia NullReferenceException
# nell'event handler MouseDown, uccidendo il message loop.
$showContextMenu = [System.Windows.Forms.NotifyIcon].GetMethod(
    'ShowContextMenu',
    [System.Reflection.BindingFlags]'NonPublic,Instance'
)

# [FIX #3] Guardia anti-rientranza per il menu del tasto sinistro.
# Evita che click ravvicinati aprano/sovrappongano piu volte il menu.
$script:menuShowing = $false

# [FIX #3] Ripristino della ContextMenuStrip UNIFICATO sull'evento Closed.
# Prima la ContextMenuStrip veniva riportata a $contextSystem nella riga
# SUBITO DOPO l'apertura del menu del tasto sinistro. Questo e corretto solo
# nel percorso con reflection (ShowContextMenu e BLOCCANTE: ritorna a menu gia
# chiuso), ma e SBAGLIATO nel fallback $context.Show() che NON e bloccante:
# la riga di ripristino girava mentre il menu era ancora aperto, lasciando uno
# stato incoerente. Registrando il ripristino sull'evento Closed (che scatta
# alla chiusura in ENTRAMBI i percorsi) lo stato resta sempre coerente.
$context.add_Closed({
    param($s, $e)
    try { $notifyIcon.ContextMenuStrip = $contextSystem } catch {}
    $script:menuShowing = $false
})

$notifyIcon.add_MouseDown({
    param($sender, $e)
    # [FIX #6] try/catch anche qui
    try {
        if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Left) {
            # [FIX #3] Niente apertura se il menu e gia in mostra (anti-rientranza)
            if ($script:menuShowing) { return }
            $script:menuShowing = $true
            $notifyIcon.ContextMenuStrip = $context

            # [FIX #5] Fallback se la reflection non e disponibile.
            # [FIX #3] In entrambi i percorsi il ripristino di $contextSystem e
            # demandato all'handler Closed registrato sopra, cosi funziona sia
            # con ShowContextMenu (bloccante) sia con .Show() (non bloccante).
            if ($null -ne $showContextMenu) {
                $showContextMenu.Invoke($notifyIcon, $null)
            } else {
                # Fallback pubblico: mostra il menu alla posizione del cursore
                $context.Show([System.Windows.Forms.Cursor]::Position)
            }
        }
    } catch {
        # [FIX #3] In caso di errore libera la guardia per non bloccare il menu
        $script:menuShowing = $false
        Write-Log "Errore MouseDown: $($_.Exception.Message)"
    }
})

$notifyIcon.ContextMenuStrip = $contextSystem

# Balloon informativo al primo avvio
try {
    $notifyIcon.BalloonTipTitle = "FastLink"
    $notifyIcon.BalloonTipText  = "Clic sinistro per i collegamenti, destro per le opzioni."
    $notifyIcon.ShowBalloonTip(500)
}
catch {
    Write-Log "Errore Balloon: $($_.Exception.Message)"
}

# [FIX H] Application.Run wrappato in try/finally: garantisce il rilascio
# del mutex e il dispose delle risorse anche se il loop termina per via di
# un'eccezione, non solo per un click esplicito su "Esci".
# [FIX M] L'Icon caricata da file viene disposta esplicitamente qui.
try {
    [System.Windows.Forms.Application]::Run()
}
catch {
    # [EXIT-LOG] Eccezione che ha fatto terminare il message loop.
    $script:exitReason = "Eccezione che ha terminato Application.Run(): $($_.Exception.Message)"
    Write-Log "ECCEZIONE su Application.Run(): $($_.Exception)"
}
finally {
    Write-Log "Cleanup finale (uscita da Application.Run)"

    # [EXIT-LOG] Registra la CAUSA dell'uscita.
    # Se $script:exitReason e ancora $null nessun percorso di terminazione
    # previsto dal codice (click su Esci / eccezione UI / eccezione fatale)
    # e stato attraversato: il processo e quasi certamente stato terminato
    # DALL'ESTERNO - tipicamente l'Utilita di pianificazione (limite di durata
    # dell'attivita, condizioni di alimentazione/inattivita), la chiusura
    # della sessione utente, oppure un kill da Task Manager.
    if ([string]::IsNullOrEmpty($script:exitReason)) {
        $script:exitReason = "SCONOSCIUTA - nessun percorso di uscita interno attraversato (probabile terminazione esterna: Utilita di pianificazione / fine sessione / kill, oppure crash nativo non gestito)"
    }
    Write-Log "Causa di uscita: $script:exitReason"

    try {
        if ($notifyIcon) {
            $notifyIcon.Visible = $false
            $notifyIcon.Dispose()
        }
    } catch {}
    try {
        if ($script:loadedIcon) {
            $script:loadedIcon.Dispose()
            $script:loadedIcon = $null
        }
    } catch {}
    Invoke-ReleaseMutex
    Write-Log "===== FastLink terminato ====="
}

# =====================================================================
# [NON-BLOCKING] Esecuzione non bloccante dei target a console (ATTIVA)
# =====================================================================
# Questa variante avvia i programmi tramite Start-EntryProcess, che sceglie
# il metodo in base al tipo di eseguibile:
#   - Target a CONSOLE: eseguibile PE con Subsystem=3 (rilevato leggendo
#     l'header PE) oppure script .bat/.cmd. Avviati con
#     [System.Diagnostics.Process]::Start + ProcessStartInfo e
#     UseShellExecute=$true: il processo parte detached e Start() ritorna
#     subito, quindi il message loop della tray NON si blocca. Gli argomenti
#     ($ArgLine) sono passati VERBATIM, senza il re-quoting di Start-Process.
#   - Target GUI o non determinato: operatore '&', fedele negli argomenti e
#     gia' non bloccante per i programmi GUI (es. vncviewer).
#
# Per estendere le estensioni trattate come 'console' modificare
# $consoleScriptExts in Start-EntryProcess. La rilevazione PE vale solo per
# .exe/.com; per .ps1/.vbs/.py/.jar si resta sull'operatore '&' perche'
# l'associazione ShellExecute di questi tipi puo' essere imprevedibile
# (es. .ps1 spesso associato all'editor anziche' all'esecuzione).
