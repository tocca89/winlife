#!/bin/bash
# Builds WinLife.app (release) in ./dist, signed with the first "Apple Development" identity in the keychain
# (stable signature = macOS keeps the Accessibility / Screen Recording permissions across rebuilds).
# Falls back to ad-hoc signing when no identity is found. Override with: SIGN_IDENTITY=<sha1 or name> ./build.sh
set -euo pipefail
cd "$(dirname "$0")"
# Outside ~/Documents: iCloud sync corrupts the build database ("disk I/O error").
BUILD_DIR="${TMPDIR:-/tmp}/winlife-build"
swift build -c release --scratch-path "$BUILD_DIR"
VERSION=0.1.0
BUILD_NUMBER=1
APP=dist/WinLife.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BUILD_DIR/release/WinLife" "$APP/Contents/MacOS/WinLife"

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

IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')}"
if [ -n "$IDENTITY" ]; then
  codesign --force --deep --sign "$IDENTITY" "$APP"
  echo "✓ Firmato con identità $IDENTITY"
else
  codesign --force --deep --sign - "$APP"
  echo "⚠︎ Nessuna identità Apple Development: firma ad-hoc (i permessi si azzerano a ogni build)"
fi
echo "✓ Creato $APP"
