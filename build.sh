#!/bin/bash
# Builds WinLife.app (release) in ./dist.
# - Default: signed with the first "Apple Development" identity (stable signature = macOS keeps the
#   Accessibility / Screen Recording permissions across rebuilds); ad-hoc if there is none.
# - RELEASE=1: signed with the "Developer ID Application" identity, hardened runtime + secure timestamp,
#   ready for notarization (see release.sh / notarize.sh). Fails if there is no Developer ID.
# Override the identity with SIGN_IDENTITY=<sha1 or name>. Version: VERSION file (or VERSION=x.y.z env).
set -euo pipefail
cd "$(dirname "$0")"
# Outside ~/Documents: iCloud sync corrupts the build database ("disk I/O error").
BUILD_DIR="${TMPDIR:-/tmp}/winlife-build"
swift build -c release --scratch-path "$BUILD_DIR"
VERSION="${VERSION:-$(cat VERSION 2>/dev/null || echo 0.1.0)}"
BUILD_NUMBER="${BUILD_NUMBER:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}"
APP=dist/WinLife.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Library/LaunchDaemons"
cp "$BUILD_DIR/release/WinLife" "$APP/Contents/MacOS/WinLife"
# Battery module: privileged helper (launchd daemon registered with SMAppService.daemon).
# Names must match HelperConstants in Sources/WinLifeBatteryCore/HelperProtocol.swift.
HELPER_ID=app.winlife.WinLife.helper
cp "$BUILD_DIR/release/WinLifeHelper" "$APP/Contents/MacOS/WinLifeHelper"
cat > "$APP/Contents/Library/LaunchDaemons/$HELPER_ID.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$HELPER_ID</string>
  <key>BundleProgram</key><string>Contents/MacOS/WinLifeHelper</string>
  <key>MachServices</key><dict><key>$HELPER_ID</key><true/></dict>
  <key>AssociatedBundleIdentifiers</key><array><string>app.winlife.WinLife</string></array>
  <key>StandardErrorPath</key><string>/var/log/WinLifeHelper.log</string>
</dict></plist>
PLIST

if [ ! -f Resources/AppIcon.icns ]; then
  mkdir -p Resources
  ICONSET="$BUILD_DIR/AppIcon.iconset"; rm -rf "$ICONSET"; mkdir -p "$ICONSET"
  swift Scripts/make_icon.swift "$BUILD_DIR/icon.png"
  for s in 16 32 128 256 512; do
    sips -z $s $s "$BUILD_DIR/icon.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
    sips -z $((s*2)) $((s*2)) "$BUILD_DIR/icon.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o Resources/AppIcon.icns
fi
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>WinLife</string>
  <key>CFBundleDisplayName</key><string>WinLife</string>
  <key>CFBundleIdentifier</key><string>app.winlife.WinLife</string>
  <key>CFBundleExecutable</key><string>WinLife</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>en</string><string>it</string><string>es</string><string>fr</string><string>de</string><string>pt</string></array>
  <key>NSAppleEventsUsageDescription</key><string>WinLife reads the files selected in Finder when you press ⌃⌥R.</string>
</dict></plist>
PLIST

# Localized system texts (permission prompt) + makes macOS treat the app as localized
loc() { mkdir -p "$APP/Contents/Resources/$1.lproj"; printf '"NSAppleEventsUsageDescription" = "%s";\n' "$2" > "$APP/Contents/Resources/$1.lproj/InfoPlist.strings"; }
loc en "WinLife reads the files selected in Finder when you press ⌃⌥R."
loc it "WinLife legge i file selezionati nel Finder quando premi ⌃⌥R."
loc es "WinLife lee los archivos seleccionados en el Finder cuando pulsas ⌃⌥R."
loc fr "WinLife lit les fichiers sélectionnés dans le Finder lorsque vous appuyez sur ⌃⌥R."
loc de "WinLife liest die im Finder ausgewählten Dateien, wenn du ⌃⌥R drückst."
loc pt "O WinLife lê os arquivos selecionados no Finder quando você pressiona ⌃⌥R."

if [ "${RELEASE:-0}" = "1" ]; then
  IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/Developer ID Application/ {print $2; exit}')}"
  [ -n "$IDENTITY" ] || { echo "✗ RELEASE=1 needs a 'Developer ID Application' certificate in the keychain"; exit 1; }
  # Notarization requires the hardened runtime and a secure timestamp on every executable.
  codesign --force --options runtime --timestamp --identifier "$HELPER_ID" --sign "$IDENTITY" "$APP/Contents/MacOS/WinLifeHelper"
  codesign --force --options runtime --timestamp --entitlements WinLife.entitlements --sign "$IDENTITY" "$APP"
  codesign --verify --strict --verbose=1 "$APP"
  echo "✓ Firmato per la distribuzione (Developer ID) con identità $IDENTITY"
  echo "✓ Creato $APP"
  exit 0
fi
IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')}"
if [ -n "$IDENTITY" ]; then
  # The helper is signed first with its own identifier (the helper and the app check each other's
  # identifier + Team ID over XPC); the app is then signed without --deep so the helper keeps it.
  codesign --force --options runtime --identifier "$HELPER_ID" --sign "$IDENTITY" "$APP/Contents/MacOS/WinLifeHelper"
  codesign --force --sign "$IDENTITY" "$APP"
  echo "✓ Firmato con identità $IDENTITY"
else
  # Ad-hoc: the helper has no Team ID and refuses every connection (battery control via helper disabled).
  codesign --force --identifier "$HELPER_ID" --sign - "$APP/Contents/MacOS/WinLifeHelper"
  codesign --force --sign - "$APP"
  echo "⚠︎ Nessuna identità Apple Development: firma ad-hoc (i permessi si azzerano a ogni build)"
fi
echo "✓ Creato $APP"
