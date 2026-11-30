#!/bin/bash
# Notarizes and staples a Developer ID–signed DMG (or zip/app) with Apple's notary service.
# One-time setup (needs a paid Apple Developer account and an app-specific password from account.apple.com):
#   xcrun notarytool store-credentials WinLife-notary --apple-id <your Apple ID> --team-id <TEAMID> --password <app-specific password>
# Usage: ./notarize.sh dist/WinLife-x.y.z.dmg     (profile name override: NOTARY_PROFILE=...)
set -euo pipefail
cd "$(dirname "$0")"
FILE="${1:?usage: ./notarize.sh <file.dmg>}"
PROFILE="${NOTARY_PROFILE:-WinLife-notary}"
echo "→ Invio a Apple per la notarizzazione ($FILE)…"
xcrun notarytool submit "$FILE" --keychain-profile "$PROFILE" --wait
echo "→ Graffetta del ticket (staple)…"
xcrun stapler staple "$FILE"
xcrun stapler validate "$FILE"
spctl --assess --type open --context context:primary-signature --verbose "$FILE" || true
echo "✓ Notarizzato: $FILE"
