# Releasing WinLife (maintainers)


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
