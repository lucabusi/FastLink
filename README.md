# FastLink

> Menu tray leggero per Windows con collegamenti rapidi a sessioni **VNC**, **percorsi di rete**, **cartelle locali**, siti web e prorammi eseguibili, configurabile tramite un singolo file JSON.

![Versione](https://img.shields.io/badge/versione-v1.3-blue)
![PowerShell](https://img.shields.io/badge/PowerShell-5.1-5391FE?logo=powershell&logoColor=white)
![Piattaforma](https://img.shields.io/badge/piattaforma-Windows-0078D6?logo=windows&logoColor=white)
![Licenza](https://img.shields.io/badge/licenza-MIT-green)

---

## Indice

- [A cosa serve](#a-cosa-serve)
- [Funzionalità](#funzionalità)
- [Requisiti](#requisiti)
- [Installazione](#installazione)
- [Configurazione (`elenco_link.json`)](#configurazione-elenco_linkjson)
- [Uso](#uso)
- [Avvio automatico con Task Scheduler](#avvio-automatico-con-task-scheduler)
- [Log e diagnostica](#log-e-diagnostica)
- [Note tecniche](#note-tecniche)
- [Risoluzione problemi](#risoluzione-problemi)
- [Licenza](#licenza)

---

## A cosa serve

FastLink risolve un problema concreto degli ambienti aziendali Windows: avere a portata di click una collezione di **collegamenti eterogenei** (sessioni VNC verso macchinari, share di rete, cartelle locali, applicazioni con parametri) senza ingombrare il desktop o la barra delle applicazioni.

Vive nella **tray di sistema** come una singola icona: un click sinistro apre il menu dei collegamenti, un click destro le opzioni di gestione. La lista è centralizzata in un file JSON facile da modificare e distribuire.

---

## Funzionalità

- 📋 **Sezioni dinamiche** — VNC, RETE, VARIE (e qualsiasi altra sezione tu aggiunga al JSON, senza modificare lo script)
- 🔗 **Tre tipi di voce**:
  - `Path` → apre un percorso in Explorer o un URL nel browser
  - `RunPrg` → lancia un eseguibile con parametri (perfetto per sessioni VNC)
  - **Mappa come unità** → disponibile sulle voci della sezione `RETE` con `Path` UNC
- 🔐 **Single instance** — un solo processo per utente (mutex `Local\`)
- 📝 **Log con rotazione automatica** a 1 MB
- 🔄 **Refresh a caldo** — modifica il JSON, click su "Aggiorna elenco" e il menu si ricostruisce
- 🛠️ **Auto-rimappatura drive** — utile quando lo script viene avviato dal Task Scheduler con un token che non vede le unità di rete persistenti dell'utente
- 🌐 **Variabili d'ambiente espanse** nei path (es. `C:\Users\%USERNAME%`)
- 🎨 **Icona personalizzabile** — sostituisci `fastlink.ico` accanto allo script

---

## Requisiti

- **Windows 10/11** (o Server 2016+)
- **PowerShell 5.1** (incluso in Windows)
- **.NET Framework** con `System.Windows.Forms` e `System.Drawing` (presenti di default)
- (Opzionale) **UltraVNC** o altro client VNC se si vogliono usare voci nella sezione VNC

---

## Installazione

1. **Clona il repository** (o scarica i file) in una cartella stabile, ad esempio `C:\Scripts\FastLink`:
   ```powershell
   git clone https://github.com/<tuo-username>/fastlink.git C:\Scripts\FastLink
   ```

2. **Avvia FastLink** la prima volta:
   ```powershell
   powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File "C:\Scripts\FastLink\FastLink.ps1"
   ```
   Al primo avvio, se manca `elenco_link.json`, ne viene creato uno di esempio nella stessa cartella dello script.

3. **(Opzionale) Aggiungi un'icona personalizzata** salvando un file `fastlink.ico` nella cartella dello script. Se assente, viene usata l'icona di sistema "Information".

---

## Configurazione (`elenco_link.json`)

Il file `elenco_link.json` è un oggetto JSON in cui **ogni proprietà è una sezione del menu** e ogni valore è un array di voci.

### Struttura di una voce

| Campo    | Obbligatorio | Descrizione                                                              |
|----------|:-:|--------------------------------------------------------------------------|
| `Name`   | ✓ | Testo visualizzato nel menu                                              |
| `Path`   | * | Percorso locale, UNC o URL (`http://`, `https://`)                       |
| `RunPrg` | * | Comando da eseguire con eventuali argomenti                              |

> *Una voce deve avere **`Path`** _oppure_ **`RunPrg`** (uno dei due).*

### Esempio completo

```json
{
  "VNC": [
    {
      "Name": "192.168.100.14_HMI",
      "RunPrg": "C:\\Program Files\\uvnc bvba\\UltraVNC\\vncviewer.exe -connect 192.168.100.14 -password vncpassword"
    },
    {
      "Name": "192.168.100.42_HMI",
      "RunPrg": "C:\\Program Files\\uvnc bvba\\UltraVNC\\vncviewer.exe -connect 192.168.100.42 -password vncpassword"
    }
  ],
  "RETE": [
    {
      "Name": "Images",
      "Path": "\\\\server\\subfolder1\\images"
    },
    {
      "Name": "Documenti Team",
      "Path": "\\\\srv-files\\team"
    }
  ],
  "VARIE": [
    { "Name": "Cartella personale", "Path": "C:\\Users\\%USERNAME%" },
    { "Name": "Download",           "Path": "C:\\Users\\%USERNAME%\\Downloads" },
    { "Name": "Wiki interna",       "Path": "https://wiki.azienda.local" }
  ]
}
```

### Note importanti sul JSON

- I **backslash vanno raddoppiati** (`\\`) perché in JSON il singolo `\` è un carattere di escape
- Le **variabili d'ambiente** (`%USERNAME%`, `%APPDATA%`, ...) vengono espanse automaticamente al click
- Le sezioni sono **completamente dinamiche**: aggiungere una nuova sezione al JSON la fa apparire nel menu senza modificare lo script
- Solo per le voci della sezione **`RETE`** con `Path` UNC viene mostrata la voce **"Mappa come unità..."**

---

## Uso

### Click sinistro sull'icona della tray
Apre il menu dei collegamenti, organizzato per sezione. Per ogni voce è disponibile:
- **Apri** / **Esegui** — esegue il `Path` o il `RunPrg`
- **Mappa come unità...** — _solo per `RETE` con `Path`_: apre un dialog per scegliere la lettera di unità e se rendere persistente la connessione

### Click destro sull'icona della tray
Mostra il menu di gestione:
- **Aggiorna elenco** — rilegge `elenco_link.json` e ricostruisce il menu (utile dopo aver modificato il JSON)
- **Esci** — chiude FastLink

---

## Avvio automatico con Task Scheduler

Per lanciare FastLink automaticamente al login dell'utente, usare **Utilità di pianificazione**:

1. Apri **Utilità di pianificazione** → **Crea attività…**
2. **Generale**
   - Nome: `FastLink`
   - Spunta **"Esegui solo se l'utente è connesso"**
3. **Attivazione**: nuovo trigger → **All'accesso** dell'utente desiderato
4. **Azioni**: nuova azione → **Avvio programma**
   - **Programma/script**:
     ```
     C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe
     ```
   - **Argomenti**:
     ```
     -NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File "C:\Scripts\FastLink\FastLink.ps1"
     ```
5. **Condizioni**: deseleziona "Avvia l'attività solo se il computer è alimentato a corrente alternata" se è un portatile
6. **Impostazioni**: deseleziona "Arresta l'attività se viene eseguita per più di…"

> **Importante:** il flag `-STA` è obbligatorio (Windows Forms richiede single-threaded apartment) e `-WindowStyle Hidden` evita di vedere la console PowerShell all'avvio.

---

## Log e diagnostica

FastLink scrive un log di diagnostica in `FastLink.log`, accanto allo script stesso. Il file:

- viene **ruotato automaticamente** quando supera **1 MB** (azzerato e ripartito da zero)
- usa apertura in modalità **share read/write**, quindi può essere letto in tempo reale (es. con `Get-Content -Wait`) senza interferire con la scrittura
- registra: avvio, sessione e utente, stato dei drive, ricostruzione menu, esecuzione voci, errori

Per ispezionare il log mentre FastLink è in esecuzione:

```powershell
Get-Content "C:\Scripts\FastLink\FastLink.log" -Wait -Tail 50
```

---

## Note tecniche

Lo script include diversi accorgimenti per essere robusto in produzione:

- **Mutex `Local\`** invece di `Global\` — il prefisso globale richiede il privilegio "Create global objects" che non è sempre disponibile per gli account utente standard avviati dal Task Scheduler
- **`[System.IO.DriveInfo]::GetDrives()`** invece di `Test-Path` per controllare i drive — evita timeout SMB di 30-60 secondi all'avvio se uno share è offline
- **Try/catch in tutti gli event handler** — un'eccezione non gestita in Windows Forms termina il message loop e fa "scomparire" l'app silenziosamente
- **Dispose esplicito** di `NotifyIcon`, `Icon`, `Form` di dialog e dei `ToolStripItem` precedenti — necessario per app long-running, evita leak di handle GDI/Win32
- **`net use` con timeout di 30s** sulla mappatura unità — se lo share è irraggiungibile l'app non si blocca
- **Reflection con fallback** sul metodo non pubblico `ShowContextMenu` di `NotifyIcon` — se l'API interna cambia in un aggiornamento .NET, viene usato il fallback `Show(Cursor.Position)`
- **Cleanup nel `finally`** di `Application::Run` — garantisce rilascio mutex e dispose risorse anche se il loop termina per eccezione

---

## Risoluzione problemi

### L'icona non appare nella tray
- Verifica nel log se compare la riga `===== FastLink avviato =====`
- Controlla che PowerShell sia avviato con `-STA` (obbligatorio per Windows Forms)
- Verifica che non ci siano già altre istanze in esecuzione (`Get-Process powershell`)

### "Errore JSON" nel menu
- Il file `elenco_link.json` ha sintassi non valida — controllalo con un editor che evidenzi errori JSON o con:
  ```powershell
  Get-Content elenco_link.json -Raw | ConvertFrom-Json
  ```

### Le voci VNC non si aprono
- Verifica che il path in `RunPrg` sia corretto (usa `\\` per i backslash)
- Apri il log: la riga `Eseguo RunPrg:` mostra il comando effettivamente lanciato

### Il drive di rete non è visibile quando avviato dal Task Scheduler
È un comportamento noto di Windows: il token utente del Task Scheduler ha visibilità diversa sui drive persistenti. FastLink prova a rimappare automaticamente i drive elencati in `$drivesToCheck` (default: `G`) leggendo `HKCU:\Network`. Per aggiungere altri drive, modifica la riga:

```powershell
$drivesToCheck = @("G", "Z")  # esempio: anche Z:
```

### Voglio modificare la lista dei link senza riavviare
Modifica `elenco_link.json` con un editor di testo, poi click destro sull'icona → **Aggiorna elenco**. Il menu si ricostruisce immediatamente.

---

## Licenza

Distribuito con licenza **MIT**. Vedi il file `LICENSE` per i dettagli.
