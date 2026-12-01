<p align="center">
  <img src="docs/icon.png" width="128" alt="WinLife icon">
</p>

<h1 align="center">WinLife</h1>
<p align="center"><b>Eleven Mac utilities. One menu bar app.</b><br>Screenshots, clipboard, colors, windows, battery and files — native, offline, no subscriptions.</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue.svg" alt="MIT License"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-black.svg" alt="macOS 14+">
  <img src="https://img.shields.io/badge/Apple%20silicon-native-black.svg" alt="Apple silicon">
  <img src="https://img.shields.io/badge/Swift-6-orange.svg" alt="Swift 6">
  <a href="../../releases/latest"><img src="https://img.shields.io/github/v/release/tocca89/winlife?label=download" alt="Latest release"></a>
</p>

<p align="center"><a href="README.it.md">🇮🇹 Leggi in italiano</a></p>

---

Instead of a dozen menu bar apps, WinLife bundles the tools you reach for every day into one native Swift app.
Turn each module on or off in Settings; every module asks only for the permissions it really needs, when you enable it.
Everything runs **locally on your Mac**: no accounts, no uploads, no tracking.

<p align="center">
  <img src="docs/editor.png" width="820" alt="Screenshot editor with arrows, numbered markers, pixelation and spotlight">
</p>

## What's inside

| | Module | What it does |
|---|---|---|
| 📸 | **Screenshot** | Area ⇧⌘4 · window ⇧⌘3 · active window ⇧⌘2 · full screen ⇧⌘1 · **scrolling capture with auto-scroll** ⇧⌘7 · instant **text & QR recognition** ⌃⌥⌘O. Editor with fat arrows, numbered markers, shapes, text, highlighter, pixelate/blur, spotlight, smart erase, ruler with auto-measure, eyedropper, crop on Return, backdrop, pin to screen, drag out, "hide personal data". Auto-save + copy, floating thumbnail, re-assignable shortcuts. |
| 📋 | **Clipboard history** | Its own menu bar icon with instant search, pinned items, ⌃⇧V panel at the mouse, ⌘1–9 quick paste. Skips passwords (concealed pasteboard types) and excluded apps; history file readable only by you. |
| 🎨 | **Color picker** | Eyedropper ⌃⇧C anywhere on screen; Hex, RGB, HSL, **OKLCH**, CMYK, SwiftUI, NSColor; history; own menu bar icon. |
| 🔄 | **File converter** | Drag a file, tap ⇧ ⌘ ⌃: a radial wheel of conversions at your cursor (the engine of [Rondo](https://github.com/tocca89/rondo)). Images, audio, video, PDF, documents, **Excel (.xlsx/.xls) → CSV / JSON / PDF / HTML / Markdown**, **CSV/TSV → Excel**, **XML → JSON / CSV / Excel**, archives. |
| 🔋 | **Battery** | Charge limit, Sailing mode, heat protection, discharge to the limit while plugged in, top up to 100 %, calibration, MagSafe LED, battery health. Uses macOS's native charge limit where available and a small signed helper for the rest. |
| ☕ | **Keep awake** | Indefinitely, for a duration, until a time, or while an app runs; optional display sleep; triggers on power adapter / launch / low battery. ⌃⌥⌘K. |
| ⌨️ | **Alt-Tab** | Hold ⌥ and press Tab to switch between **windows** (not apps) with live thumbnails; W / M / Q / H on the selection. |
| 🪟 | **Dock previews** | Hover an app in the Dock to see its windows — even minimized ones — then click to switch, close or minimize. |
| ❌ | **True close** | Closing an app's last window quits it, like on Windows (Finder and your exclusions stay open; unsaved documents still ask). |
| ✂️ | **Finder cut & paste** | ⌘X then ⌘V moves files in Finder. |
| 📊 | **System monitor** | CPU, RAM and temperature in the menu bar, with a graph and top processes. |

Available in **English, Italiano, Español, Français, Deutsch and Português** (follows your system language, or pick one in Settings).

<p align="center">
  <img src="docs/settings-clipboard.png" width="400" alt="Clipboard settings">
  <img src="docs/settings-battery.png" width="400" alt="Battery settings">
</p>

## Install

1. Download `WinLife-x.y.z.dmg` from [Releases](../../releases/latest).
2. Open it and drag **WinLife** into **Applications**.
3. First launch: WinLife isn't notarized by Apple yet, so macOS blocks it once.
   Open **System Settings → Privacy & Security** and click **Open Anyway** (or run `xattr -dr com.apple.quarantine /Applications/WinLife.app`).

WinLife lives in the menu bar; open **Settings…** from its icon to turn modules on or off.

### Permissions

| Permission | Used by |
|---|---|
| Accessibility | Alt-Tab, Dock previews, True close, Finder cut & paste, direct paste from the clipboard, screenshot auto-scroll |
| Screen Recording | Screenshot, Alt-Tab and Dock thumbnails |
| Background item (helper) | Battery: discharge and MagSafe LED. Installed only when you click *Install helper*; it accepts commands only from WinLife and always re-enables charging when it stops |

**Updates:** WinLife can check GitHub for new releases (off by default; nothing about you is sent). An update is installed in place only if its Ed25519 signature matches the key built into the app.

## Build from source

Requires the Xcode **Command Line Tools** with Swift 6.2 or later — Xcode itself is not needed.

```bash
git clone https://github.com/tocca89/winlife.git
cd winlife
./build.sh        # → dist/WinLife.app (signed with your Apple Development certificate if you have one)
./make_dmg.sh     # → dist/WinLife-x.y.z.dmg
swift test --scratch-path "${TMPDIR:-/tmp}/winlife-build" \
  -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing
```

Command-line mode for the converter:

```bash
dist/WinLife.app/Contents/MacOS/WinLife --list convert prices.xml
dist/WinLife.app/Contents/MacOS/WinLife --run convert Excel prices.xml
```

## Project layout

```
Sources/WinLife/
  App/              menu bar shell, Settings window
  Core/             module registry, permissions, hot keys, localization, updater, HUD
  Modules/<Name>/   one folder per module (Screenshot, Clipboard, Battery, AltTab, …)
Sources/WinLifeHelper/       privileged helper for the Battery module
Sources/WinLifeBatteryCore/  SMC access and the helper's XPC protocol
Scripts/                     icon, DMG background and update-signing tools
```

Code rules (Swift 6 concurrency patterns, module checklist) are in [CONCURRENCY.md](CONCURRENCY.md); releasing, Developer ID and notarization in [docs/RELEASING.md](docs/RELEASING.md).

## Credits

WinLife's modules follow the features of apps we love: Shottr, Maccy, System Color Picker, AlDente, Amphetamine, AltTab, DockDoor, Swift Quit, Command X and Stats. No code from GPL or proprietary apps is used; MIT-licensed sources are credited where ported.

## License

[MIT](LICENSE) — free to use, modify and share.
