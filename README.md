# WinLife

A native macOS menu bar app that brings 11 utilities together in a single app.
Plan and module list: [`../winlife-plan-v2.md`](../winlife-plan-v2.md). Code rules: [`CONCURRENCY.md`](CONCURRENCY.md).

## Status

| Phase | Content | Status |
|---|---|---|
| 0 | Skeleton from Rondo, Swift 6, modules, permissions, hot keys, Settings, signing | ✅ |
| 1 | System Monitor, Clipboard + Color Picker (Window Snap and Always on Top removed) | ✅ (panels still to test by hand) |
| 2 | Alt-Tab + Dock Preview, Screenshot, True Close/Minimize + Cut & Paste | ✅ (GUI still to test by hand) |
| 3 | Battery Manager (native macOS limit + SMC helper for discharge/LED), Caffeinate | ✅ verified live on M4 / macOS 27.2 |
| 4 | Translations, polish, DMG | — |

Active modules: File Converter (Rondo), System Monitor (Stats), Clipboard (Maccy), Color Picker (System Color Picker). `Modules/WindowEngine/` holds the Accessibility window helpers for Phase 2.

## Structure

```
Sources/WinLife/
├── App/        main.swift, AppDelegate (menu bar), SettingsWindow
├── Core/       Module + ModuleRegistry, Permissions, HotkeyManager, Localization,
│               Updater, HUD/FloatShelf, Log, Shell/Jobs, UI helpers
└── Modules/
    └── FileConverter/   Rondo: wheel, catalog, *Ops, ffmpeg, onboarding
```

## Build

```bash
./build.sh && open dist/WinLife.app
```

Requires only the Command Line Tools (Swift 6.2+). Xcode is not needed.

## Before the first public release

- `Core/Updater.swift`: the `tocca89/winlife` repo doesn't exist yet. `AutoInstaller.publicKeyBase64` is still Rondo's key: generate a new pair with `Scripts/update_keygen.swift`.
- App icon: `Scripts/make_icon.swift` still draws Rondo's icon.
- Distribution to others: Developer ID + notarization.
