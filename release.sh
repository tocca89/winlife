#!/bin/bash
# Publishes a WinLife release on GitHub (tocca89/winlife), which the in-app updater then offers to users.
#   ./release.sh 0.2.0 [notes.md]
# Steps: bump VERSION → build → DMG → (Developer ID: codesign + notarize + staple) → Ed25519 update signature
#        → commit + tag → push → GitHub Release with the DMG and its .sig.
# Without a Developer ID the release is signed with Apple Development and NOT notarized: it installs and
# auto-updates for you, but other people get a Gatekeeper warning on first launch.
set -euo pipefail
cd "$(dirname "$0")"
V="${1:?usage: ./release.sh <version> [notes.md]}"
NOTES="${2:-}"
[ -z "$(git status --porcelain)" ] || { echo "✗ Working tree not clean: commit first"; exit 1; }
git rev-parse "v$V" >/dev/null 2>&1 && { echo "✗ Tag v$V already exists"; exit 1; }

echo "$V" > VERSION
export VERSION="$V"
DEVID=$(security find-identity -v -p codesigning | awk '/Developer ID Application/ {print $2; exit}')
if [ -n "$DEVID" ]; then
  RELEASE=1 ./build.sh
else
  echo "⚠︎ Nessun Developer ID: release firmata Apple Development, non notarizzata."
  ./build.sh
fi
SKIP_UPDATE_SIGN=1 ./make_dmg.sh
DMG="dist/WinLife-$V.dmg"
if [ -n "$DEVID" ]; then
  codesign --force --timestamp --sign "$DEVID" "$DMG"
  ./notarize.sh "$DMG"
fi
swift Scripts/sign_update.swift "$DMG"   # signs the final (stapled) bytes

git add VERSION
git diff --cached --quiet || git commit -m "Release $V"
git tag -a "v$V" -m "WinLife $V"
git push origin HEAD "v$V"
if [ -n "$NOTES" ]; then
  gh release create "v$V" "$DMG" "$DMG.sig" --title "WinLife $V" --notes-file "$NOTES"
else
  gh release create "v$V" "$DMG" "$DMG.sig" --title "WinLife $V" --generate-notes
fi
echo "✓ Release v$V pubblicata"
