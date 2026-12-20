#!/bin/sh
# Writes the release manifest `latest.json` for a release zip: version, build and minimum macOS
# from the app inside the zip, the zip's SHA-256 and size.
#
#   scripts/make-manifest.sh <Flurry.zip> <out.json>
#
# Environment: ROLLOUT (0 to 100, default 100), RELEASE_NOTES (one line, default empty).
set -eu
ZIP="${1:?usage: make-manifest.sh <Flurry.zip> <out.json>}"
OUT="${2:?usage: make-manifest.sh <Flurry.zip> <out.json>}"
ROLLOUT="${ROLLOUT:-100}"
case "$ROLLOUT" in ''|*[!0-9]*) echo "make-manifest.sh: ROLLOUT must be a whole number from 0 to 100" >&2; exit 2 ;; esac
[ "$ROLLOUT" -le 100 ] || { echo "make-manifest.sh: ROLLOUT must be from 0 to 100" >&2; exit 2; }
[ -f "$ZIP" ] || { echo "make-manifest.sh: $ZIP not found" >&2; exit 1; }
WORK="$(mktemp -d)"
ditto -x -k "$ZIP" "$WORK"
PLIST="$WORK/Flurry.app/Contents/Info.plist"
[ -f "$PLIST" ] || { echo "make-manifest.sh: $ZIP does not hold Flurry.app" >&2; exit 1; }
VERSION="$(plutil -extract CFBundleShortVersionString raw -o - "$PLIST")"
BUILD="$(plutil -extract CFBundleVersion raw -o - "$PLIST")"
MINOS="$(plutil -extract LSMinimumSystemVersion raw -o - "$PLIST")"
SHA="$(shasum -a 256 "$ZIP" | cut -d' ' -f1)"
SIZE="$(stat -f %z "$ZIP")"
VERSION="$VERSION" BUILD="$BUILD" MINOS="$MINOS" SHA="$SHA" SIZE="$SIZE" ROLLOUT="$ROLLOUT" NOTES="${RELEASE_NOTES:-}" python3 - "$OUT" <<'PY'
import json, os, sys, datetime
m = {
    "version": os.environ["VERSION"], "build": int(os.environ["BUILD"]), "sha256": os.environ["SHA"],
    "size": int(os.environ["SIZE"]), "path": "/download/Flurry.zip", "rollout": int(os.environ["ROLLOUT"]),
    "minimum_os": os.environ["MINOS"], "notes": os.environ["NOTES"].replace("\n", " ")[:300],
    "published": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%d"),
}
with open(sys.argv[1], "w") as f:
    json.dump(m, f, indent=2)
    f.write("\n")
PY
echo "Wrote $OUT (version $VERSION, build $BUILD, rollout $ROLLOUT%). The unpacked copy is in $WORK."
