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

## Releasing

Releases live on GitHub (`tocca89/winlife`); the in-app updater (Settings → General → updates) checks the
latest release, verifies its Ed25519 signature against the public key built into the app
(`AutoInstaller.publicKeyBase64`), swaps the app in place and relaunches.

```bash
./release.sh 0.2.0            # or: ./release.sh 0.2.0 notes.md
```

It bumps `VERSION`, builds, makes the DMG, signs it for the updater (private key in the login Keychain,
"WinLife update signing key" — created once with `swift Scripts/update_keygen.swift`; back it up, without it
no future update can be installed by existing users), commits, tags, pushes and creates the GitHub Release.

### Developer ID and notarization (for distributing to other people)

Without them, other Macs show a Gatekeeper warning on first launch. With a paid Apple Developer account:

1. Create a **Developer ID Application** certificate (developer.apple.com → Certificates, or Xcode → Settings →
   Accounts → Manage Certificates) and keep it in the login Keychain.
2. Store notary credentials once (app-specific password from account.apple.com):
   ```bash
   xcrun notarytool store-credentials WinLife-notary --apple-id <Apple ID> --team-id <TEAMID> --password <app-specific password>
   ```
3. `./release.sh x.y.z` then detects the Developer ID automatically: `RELEASE=1 ./build.sh` signs with the
   hardened runtime, secure timestamp and `WinLife.entitlements`, the DMG is codesigned, notarized and stapled
   (`./notarize.sh`), and only then signed for the updater.

The hardened-runtime build has been tested locally (all modules start); notarization itself needs the paid account.
