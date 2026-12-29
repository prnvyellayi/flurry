#!/bin/sh
# Builds build/Flurry.app: the menu-bar agent, the flurry CLI, flurry-sync (the leaderboard
# sync tool the other two start as a child process) and the widget extension.
#
# The app is signed for this Mac only and is not notarized. Run scripts/dev-signing.sh once to get
# a fixed local identity; without it each build is ad-hoc signed and macOS asks for Input
# Monitoring again after every rebuild.
#
# Environment:
#   FLURRY_APP_DIR          Folder to put Flurry.app in (default build). `make release` uses
#                            build/release, so a release build never replaces the app you run.
#   FLURRY_BUNDLE_ID        The app's bundle identifier (default app.flurry.Flurry). A copy built
#                            under another identifier can be registered beside an installed Flurry.
#   FLURRY_VERSION, FLURRY_BUILD
#                           Override the two constants above (tests need two versions). Release
#                            versions are bumped by editing the defaults, not by these.
#   FLURRY_SKIP_EXTENSION   Set to anything to leave the editor extension out (tests; avoids npm).
#   FLURRY_SIGN_KEYCHAIN    Keychain file holding FLURRY_SIGN_IDENTITY, when it is not in the search list.
#   FLURRY_WIDGET_SNAPSHOT  Where the widget extension reads its snapshot, relative to the home
#                            folder (default: beside the database). Only for a copy whose agent is
#                            run with FLURRY_DB pointing somewhere else.
set -eu
cd "$(dirname "$0")/.."

VERSION="${FLURRY_VERSION:-0.2.36}"
BUILD="${FLURRY_BUILD:-47}"
APP="${FLURRY_APP_DIR:-build}/Flurry.app"
BUNDLE_ID="${FLURRY_BUNDLE_ID:-app.flurry.Flurry}"
WIDGET_SNAPSHOT="${FLURRY_WIDGET_SNAPSHOT:-Library/Application Support/Flurry/widget.json}"
WIDGETS="$APP/Contents/PlugIns/FlurryWidgets.appex"

# Both values go into property lists as they are.
case "$VERSION$BUILD" in
    *[!0-9.]*) echo "bundle.sh: FLURRY_VERSION is digits and dots, FLURRY_BUILD digits" >&2; exit 2 ;;
esac
case "$BUNDLE_ID$WIDGET_SNAPSHOT" in
    *[\<\>\&]*) echo "bundle.sh: FLURRY_BUNDLE_ID and FLURRY_WIDGET_SNAPSHOT must not contain <, > or &" >&2; exit 2 ;;
esac
case "$WIDGET_SNAPSHOT" in
    /*|*..*|"") echo "bundle.sh: FLURRY_WIDGET_SNAPSHOT is a path inside the home folder, without a leading / or .." >&2; exit 2 ;;
esac

# Built once per processor type and joined, so one app runs on Apple Silicon and Intel Macs.
# Paths are kept relative: the checkout's own path may contain spaces.
for ARCH in arm64 x86_64; do
    swift build -c release --triple "$ARCH-apple-macosx14.0" --product FlurryAgent
    swift build -c release --triple "$ARCH-apple-macosx14.0" --product flurry
    swift build -c release --triple "$ARCH-apple-macosx14.0" --product flurry-sync
    swift build -c release --triple "$ARCH-apple-macosx14.0" --product FlurryWidgets
done

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
for TOOL in FlurryAgent flurry flurry-sync; do
    lipo -create ".build/arm64-apple-macosx/release/$TOOL" ".build/x86_64-apple-macosx/release/$TOOL" \
        -output "$APP/Contents/MacOS/$TOOL"
done

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleName</key><string>Flurry</string>
    <key>CFBundleDisplayName</key><string>Flurry</string>
    <key>CFBundleExecutable</key><string>FlurryAgent</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$BUILD</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>CFBundleIconFile</key><string>Flurry</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

# The editor extension ships inside the app so `flurry setup` can install it. Building it needs
# Node.js; without it the app is still built, and setup says the extension is missing.
mkdir -p "$APP/Contents/Resources"
# The icon (made by `flurry-dev iconset` and iconutil; see Resources/README.md) and the display
# typeface, which the app registers for itself at launch.
cp Resources/Flurry.icns "$APP/Contents/Resources/Flurry.icns"
# The website's three faces, and the licence each ships under.
cp Resources/Fonts/BricolageGrotesque-ExtraBold.ttf Resources/Fonts/HankenGrotesk.ttf Resources/Fonts/HankenGrotesk-Italic.ttf \
   Resources/Fonts/FragmentMono-Regular.ttf Resources/Fonts/OFL.txt Resources/Fonts/OFL-HankenGrotesk.txt \
   Resources/Fonts/OFL-FragmentMono.txt "$APP/Contents/Resources/"
if [ -z "${FLURRY_SKIP_EXTENSION:-}" ] && command -v npm >/dev/null 2>&1; then
    (cd editor-extension && { [ -d node_modules ] || npm install --no-audit --no-fund >/dev/null 2>&1; } && npm run package >/dev/null 2>&1)
fi
VSIX="$(ls editor-extension/flurry-editor-*.vsix 2>/dev/null | tail -1 || true)"
if [ -n "$VSIX" ]; then
    cp "$VSIX" "$APP/Contents/Resources/flurry-editor.vsix"
else
    echo "WARNING: editor extension not bundled (Node.js not found and no packaged .vsix present)." >&2
fi

# The widget extension: a bundle of its own inside the app, found by macOS through its Info.plist.
# Its version numbers must match the app's.
mkdir -p "$WIDGETS/Contents/MacOS"
lipo -create ".build/arm64-apple-macosx/release/FlurryWidgets" ".build/x86_64-apple-macosx/release/FlurryWidgets" \
    -output "$WIDGETS/Contents/MacOS/FlurryWidgets"
cat > "$WIDGETS/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID.widgets</string>
    <key>CFBundleName</key><string>FlurryWidgets</string>
    <key>CFBundleDisplayName</key><string>Flurry</string>
    <key>CFBundleExecutable</key><string>FlurryWidgets</string>
    <key>CFBundlePackageType</key><string>XPC!</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleSupportedPlatforms</key><array><string>MacOSX</string></array>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$BUILD</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSExtension</key>
    <dict>
        <key>NSExtensionPointIdentifier</key><string>com.apple.widgetkit-extension</string>
        <key>NSExtensionPrincipalClass</key><string>FlurryWidgets.FlurryWidgetBundle</string>
    </dict>
    <key>FlurryWidgetSnapshotPath</key><string>$WIDGET_SNAPSHOT</string>
</dict>
</plist>
PLIST

# Widget extensions must be sandboxed. The sandbox lets this one read a single file outside its
# container, the snapshot the agent writes, and nothing else of Flurry's: not the database.
# An App Group container would be the usual way to share the file, but macOS refuses an ad-hoc
# signed build any access to one, so the file stays beside the database and is named here.
ENTITLEMENTS="build/FlurryWidgets.entitlements"
cat > "$ENTITLEMENTS" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>com.apple.security.app-sandbox</key><true/>
    <key>com.apple.security.temporary-exception.files.home-relative-path.read-only</key>
    <array><string>/$WIDGET_SNAPSHOT</string></array>
</dict>
</plist>
PLIST

# Sign with the local identity from scripts/dev-signing.sh when there is one, so macOS treats every
# build as the same app and keeps the Input Monitoring grant. Otherwise ad-hoc ("-"), which works
# but loses the grant on each rebuild. FLURRY_SIGN_IDENTITY overrides both.
SIGN_ID="${FLURRY_SIGN_IDENTITY:-}"
if [ -z "$SIGN_ID" ]; then
    if security find-identity -p codesigning 2>/dev/null | grep -q '"Flurry Local Signing"'; then
        SIGN_ID="Flurry Local Signing"
    else
        SIGN_ID="-"
    fi
fi
# FLURRY_SIGN_KEYCHAIN names the keychain file holding the identity, for a build signed by an identity that is not in the search list.
KEYCHAIN_ARGS=""
if [ -n "${FLURRY_SIGN_KEYCHAIN:-}" ]; then KEYCHAIN_ARGS="--keychain $FLURRY_SIGN_KEYCHAIN"; fi
# Inside out: the app's signature seals the extension's.
codesign --force --sign "$SIGN_ID" $KEYCHAIN_ARGS "$APP/Contents/MacOS/flurry"
codesign --force --sign "$SIGN_ID" $KEYCHAIN_ARGS "$APP/Contents/MacOS/flurry-sync"
codesign --force --sign "$SIGN_ID" $KEYCHAIN_ARGS --entitlements "$ENTITLEMENTS" "$WIDGETS"
codesign --force --sign "$SIGN_ID" $KEYCHAIN_ARGS "$APP"
codesign --verify --strict --deep "$APP"
codesign --verify --strict "$WIDGETS"
echo "Built $APP"
