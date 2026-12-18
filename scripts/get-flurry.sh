#!/bin/sh
# Installs Flurry on a Mac that has nothing but this script:
#
#   curl -fsSL https://raw.githubusercontent.com/prnvyellayi/flurry/main/scripts/get-flurry.sh | sh
#
# It downloads the released app and its checksum, checks one against the other, checks the app's
# code signature, copies the app to /Applications, and runs `flurry setup`. Setup asks you to
# agree to the privacy rules and opens System Settings so you can switch on Input Monitoring:
# macOS lets no installer do that part for you.
#
# Environment, mostly for testing:
#   FLURRY_RELEASE_BASE   where Flurry.zip and Flurry.zip.sha256 live (https:// or file://)
#   FLURRY_INSTALL_DIR    where to put Flurry.app (default /Applications, else ~/Applications)
#   FLURRY_NO_SETUP=1     install only; do not run setup
set -eu

# The newest release on GitHub.
RELEASE_BASE="${FLURRY_RELEASE_BASE:-https://github.com/prnvyellayi/flurry/releases/latest/download}"

fail() { echo "flurry install: $1" >&2; exit 1; }

case "$RELEASE_BASE" in
    https://*|file://*) ;;
    *) fail "refusing to download from $RELEASE_BASE: only https:// (or file:// for testing) is allowed." ;;
esac

[ "$(uname -s)" = "Darwin" ] || fail "Flurry is a macOS app."
MAJOR="$(sw_vers -productVersion | cut -d. -f1)"
[ "$MAJOR" -ge 14 ] || fail "Flurry needs macOS 14 or later; this Mac has $(sw_vers -productVersion)."

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# A stalled connection must not hang the install: give up on one after 30 s of silence, try again
# three times, and stop altogether after five minutes. Connecting alone gets 45 s: on some networks
# the first of GitHub's addresses does not answer and curl waits 20 s before trying the next.
fetch() { curl -fsSL --connect-timeout 45 --speed-time 30 --speed-limit 1 --retry 3 --max-time 300 "$@"; }

echo "Downloading Flurry (about 7 MB; this can take a minute) …"
fetch "$RELEASE_BASE/Flurry.zip" -o "$WORK/Flurry.zip" || fail "could not download $RELEASE_BASE/Flurry.zip"
fetch "$RELEASE_BASE/Flurry.zip.sha256" -o "$WORK/Flurry.zip.sha256" || fail "could not download the checksum for Flurry.zip"

EXPECTED="$(awk '{print $1; exit}' "$WORK/Flurry.zip.sha256")"
ACTUAL="$(shasum -a 256 "$WORK/Flurry.zip" | awk '{print $1}')"
[ -n "$EXPECTED" ] && [ "$ACTUAL" = "$EXPECTED" ] || fail "the download does not match its checksum. Nothing was installed.
  expected ${EXPECTED:-<empty>}
  actual   $ACTUAL"

ditto -x -k "$WORK/Flurry.zip" "$WORK/unpacked"
SOURCE="$WORK/unpacked/Flurry.app"
[ -d "$SOURCE" ] || fail "the download does not contain Flurry.app. Nothing was installed."
codesign --verify --strict "$SOURCE" 2>/dev/null || fail "the app's code signature does not verify. Nothing was installed."

# The app must be able to run on this Mac's processor.
ARCHS="$(lipo -archs "$SOURCE/Contents/MacOS/FlurryAgent" 2>/dev/null || true)"
case " $ARCHS " in
    *" $(uname -m) "*) ;;
    *) fail "this build runs on [$ARCHS] and this Mac is $(uname -m). Nothing was installed." ;;
esac

DIR="${FLURRY_INSTALL_DIR:-}"
if [ -z "$DIR" ]; then
    if [ -w /Applications ]; then DIR="/Applications"; else DIR="$HOME/Applications"; fi
fi
mkdir -p "$DIR"
DEST="$DIR/Flurry.app"

# Quit a running copy so its files can be replaced; it saves its counts on the way out.
if pgrep -f "Flurry.app/Contents/MacOS/FlurryAgent" >/dev/null 2>&1; then
    osascript -e 'tell application id "app.flurry.Flurry" to quit' >/dev/null 2>&1 || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        pgrep -f "Flurry.app/Contents/MacOS/FlurryAgent" >/dev/null 2>&1 || break
        sleep 0.5
    done
fi

rm -rf "$DEST"
ditto "$SOURCE" "$DEST"
echo "Installed $DEST"

if [ "${FLURRY_NO_SETUP:-}" = 1 ]; then exit 0; fi

# This script usually arrives through a pipe, so setup's questions must read from the terminal.
if [ -r /dev/tty ]; then
    exec "$DEST/Contents/MacOS/flurry" setup </dev/tty
else
    echo "No terminal to ask questions on. Finish with: $DEST/Contents/MacOS/flurry setup"
fi
