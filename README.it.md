<p align="center">
  <img src="docs/icon.png" width="128" alt="Icona di WinLife">
</p>

<h1 align="center">WinLife</h1>
<p align="center"><b>Undici utility per Mac. Un'unica app nella barra dei menu.</b><br>Screenshot, appunti, colori, finestre, batteria e file — native, offline, senza abbonamenti.</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/licenza-MIT-blue.svg" alt="Licenza MIT"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-black.svg" alt="macOS 14+">
  <img src="https://img.shields.io/badge/Apple%20silicon-nativo-black.svg" alt="Apple silicon">
  <img src="https://img.shields.io/badge/Swift-6-orange.svg" alt="Swift 6">
  <a href="../../releases/latest"><img src="https://img.shields.io/github/v/release/tocca89/winlife?label=scarica" alt="Ultima versione"></a>
</p>

<p align="center"><a href="README.md">🇬🇧 Read in English</a></p>

---

Invece di una dozzina di app nella barra dei menu, WinLife riunisce gli strumenti che usi ogni giorno in un'unica app Swift nativa.
Ogni modulo si accende o si spegne dalle Impostazioni, e chiede solo i permessi che gli servono, quando lo attivi.
Tutto gira **sul tuo Mac**: niente account, niente upload, niente tracciamento.

<p align="center">
  <img src="docs/editor.png" width="820" alt="Editor degli screenshot con frecce, marcatori numerati, pixelatura e riflettore">
</p>

## Cosa c'è dentro

| | Modulo | Cosa fa |
|---|---|---|
| 📸 | **Screenshot** | Area ⇧⌘4 · finestra ⇧⌘3 · finestra attiva ⇧⌘2 · schermo intero ⇧⌘1 · **cattura con scorrimento automatico** ⇧⌘7 · **riconoscimento istantaneo di testo e QR** ⌃⌥⌘O. Editor con frecce "cicciotte", marcatori numerati, forme, testo, evidenziatore, pixelatura/sfocatura, riflettore, cancellazione intelligente, righello con misura automatica, contagocce, ritaglio con Invio, sfondo, fissa sullo schermo, trascina in altre app, "nascondi dati personali". Salvataggio e copia automatici, miniatura flottante, scorciatoie riassegnabili. |
| 📋 | **Cronologia appunti** | Icona propria nella barra dei menu con ricerca immediata, elementi fissati, pannello ⌃⇧V vicino al mouse, incolla rapido ⌘1–9. Ignora le password (tipi riservati) e le app escluse; il file della cronologia è leggibile solo da te. |
| 🎨 | **Color picker** | Contagocce ⌃⇧C ovunque sullo schermo; Hex, RGB, HSL, **OKLCH**, CMYK, SwiftUI, NSColor; cronologia; icona propria. |
| 🔄 | **Convertitore file** | Trascina un file e premi ⇧ ⌘ ⌃: una ruota di conversioni attorno al cursore (il motore di [Rondo](https://github.com/tocca89/rondo)). Immagini, audio, video, PDF, documenti, **Excel (.xlsx/.xls) → CSV / JSON / PDF / HTML / Markdown**, **CSV/TSV → Excel**, **XML → JSON / CSV / Excel**, archivi. |
| 🔋 | **Batteria** | Limite di carica, Sailing mode, protezione dal calore, scarica fino al limite con l'alimentatore collegato, carica al 100 %, calibrazione, LED MagSafe, salute della batteria. Usa il limite di carica nativo di macOS dove c'è e un piccolo helper firmato per il resto. |
| ☕ | **Mantieni sveglio** | Senza limite, per una durata, fino a un orario o finché un'app è aperta; schermo libero di spegnersi; attivazione con l'alimentatore, all'avvio o sotto una soglia di batteria. ⌃⌥⌘K. |
| ⌨️ | **Alt-Tab** | Tieni premuto ⌥ e premi Tab per passare tra le **finestre** (non le app) con anteprime dal vivo; W / M / Q / H sulla selezione. |
| 🪟 | **Anteprime Dock** | Passa il mouse su un'app nel Dock per vederne le finestre — anche quelle ridotte a icona — e sceglierne una, chiuderla o ridurla. |
| ❌ | **Chiudi davvero** | Chiudendo l'ultima finestra l'app si chiude, come su Windows (Finder e le tue esclusioni restano aperti; i documenti non salvati chiedono comunque). |
| ✂️ | **Taglia e incolla nel Finder** | ⌘X e poi ⌘V spostano i file nel Finder. |
| 📊 | **Monitor di sistema** | CPU, RAM e temperatura nella barra dei menu, con grafico e processi principali. |

Disponibile in **Italiano, English, Español, Français, Deutsch e Português** (segue la lingua del sistema, o la scegli nelle Impostazioni).

<p align="center">
  <img src="docs/settings-clipboard.png" width="400" alt="Impostazioni della cronologia appunti">
  <img src="docs/settings-battery.png" width="400" alt="Impostazioni della batteria">
</p>

## Installazione

1. Scarica `WinLife-x.y.z.dmg` da [Releases](../../releases/latest).
2. Aprilo e trascina **WinLife** in **Applicazioni**.
3. Primo avvio: WinLife non è ancora notarizzata da Apple, quindi macOS la blocca una volta.
   Apri **Impostazioni di Sistema → Privacy e sicurezza** e fai clic su **Apri comunque** (oppure esegui `xattr -dr com.apple.quarantine /Applications/WinLife.app`).

WinLife vive nella barra dei menu: dalla sua icona apri **Impostazioni…** per accendere o spegnere i moduli.

### Permessi

| Permesso | Usato da |
|---|---|
| Accessibilità | Alt-Tab, Anteprime Dock, Chiudi davvero, Taglia e incolla, incolla diretto dagli appunti, scorrimento automatico degli screenshot |
| Registrazione schermo | Screenshot, anteprime di Alt-Tab e del Dock |
| Elemento in background (helper) | Batteria: scarica e LED MagSafe. Si installa solo quando fai clic su *Installa helper*; accetta comandi solo da WinLife e riattiva sempre la ricarica quando si ferma |

**Aggiornamenti:** WinLife può controllare su GitHub se c'è una nuova versione (spento di default; non viene inviato nulla su di te). Un aggiornamento si installa da solo solo se la sua firma Ed25519 corrisponde alla chiave dentro l'app.

## Compilare dal codice

Servono i **Command Line Tools** di Xcode con Swift 6.2 o successivo — Xcode non serve.

```bash
git clone https://github.com/tocca89/winlife.git
cd winlife
./build.sh        # → dist/WinLife.app (firmata con il tuo certificato Apple Development, se ce l'hai)
./make_dmg.sh     # → dist/WinLife-x.y.z.dmg
```

## Licenza

[MIT](LICENSE) — libera da usare, modificare e condividere. Dettagli tecnici, struttura del progetto e crediti nel [README in inglese](README.md).
