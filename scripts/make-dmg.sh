#!/bin/bash
# A disk image of the release build: the app and a shortcut to Applications, to drag one onto the
# other. For people who do not use a terminal; `install.sh` on the website stays the other way in.
#
#   scripts/make-dmg.sh [app] [output.dmg]      defaults: build/release/Flurry.app, build/release/Flurry.dmg
#
# The image is signed with the release identity when it exists. That is NOT Apple's Developer ID:
# until the app is notarised, macOS stops a downloaded copy at first open and the person has to
# allow it under System Settings > Privacy & Security.
set -euo pipefail
cd "$(dirname "$0")/.."

APP="${1:-build/release/Flurry.app}"
OUT="${2:-build/release/Flurry.dmg}"
[ -d "$APP" ] || { echo "ERROR: $APP does not exist. Run make release first." >&2; exit 1; }
codesign --verify --deep --strict "$APP" || { echo "ERROR: $APP does not pass its own signature check." >&2; exit 1; }
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/Flurry.app"
ln -s /Applications "$STAGE/Applications"

rm -f "$OUT"
hdiutil create -quiet -volname "Flurry $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -imagekey zlib-level=9 "$OUT"
if security find-identity -p codesigning 2>/dev/null | grep -q '"Flurry Release Signing"'; then
    codesign --force --sign "Flurry Release Signing" "$OUT"
fi
hdiutil verify -quiet "$OUT"
shasum -a 256 "$OUT" | awk '{print $1}' > "$OUT.sha256"
echo "$OUT  Flurry $VERSION  $(du -h "$OUT" | awk '{print $1}')"
