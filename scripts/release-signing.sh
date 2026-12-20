#!/bin/sh
# Creates the identity every Flurry RELEASE is signed with, once.
#
# There is no Apple Developer ID behind Flurry, so releases are signed with one self-signed
# certificate, "Flurry Release Signing". macOS ties the Input Monitoring grant to the app's
# designated requirement (bundle identifier plus the certificate's hash), so an update from one
# release signed with this certificate to the next keeps the grant. That has only been observed on
# the developer's own Mac. The same certificate is the update's trust anchor: an update is installed
# automatically only if the new bundle satisfies the running app's own designated requirement.
#
# The identity lives in its own keychain with a random password kept beside it, so signing never
# prompts and your login keychain is not touched.
#
#   scripts/release-signing.sh                 create it if missing, and print its name
#   scripts/release-signing.sh --export <dir>  write the identity as a password-protected .p12, plus the password
#   scripts/release-signing.sh --remove        delete the keychain and the identity
#
# Overrides, so a test can make a throwaway identity that never collides with the real one:
#   FLURRY_SIGNING_NAME, FLURRY_SIGNING_DIR, FLURRY_SIGNING_KEYCHAIN
set -eu

NAME="${FLURRY_SIGNING_NAME:-Flurry Release Signing}"
DIR="${FLURRY_SIGNING_DIR:-$HOME/Library/Application Support/Flurry-release-signing}"
KEYCHAIN="${FLURRY_SIGNING_KEYCHAIN:-$HOME/Library/Keychains/flurry-release.keychain-db}"
MARK="$(basename "$KEYCHAIN")"

current_keychains() { security list-keychains -d user | sed -e 's/^ *"//' -e 's/"$//'; }

if [ "${1:-}" = "--remove" ]; then
    current_keychains | grep -vF "$KEYCHAIN" | tr '\n' '\0' | xargs -0 security list-keychains -d user -s
    security delete-keychain "$KEYCHAIN" 2>/dev/null || true
    rm -rf "$DIR"
    echo "Removed the release signing identity \"$NAME\"."
    exit 0
fi

if [ "${1:-}" = "--export" ]; then
    OUT="${2:-}"
    [ -n "$OUT" ] || { echo "release-signing.sh: --export needs a folder" >&2; exit 2; }
    [ -f "$KEYCHAIN" ] && [ -f "$DIR/password" ] || { echo "release-signing.sh: no identity yet; run scripts/release-signing.sh first" >&2; exit 1; }
    mkdir -p "$OUT"
    chmod 700 "$OUT"
    security unlock-keychain -p "$(cat "$DIR/password")" "$KEYCHAIN"
    EXPORT_PASSWORD="$(openssl rand -hex 24)"
    ( umask 077; printf '%s' "$EXPORT_PASSWORD" > "$OUT/flurry-release-signing.password" )
    security export -k "$KEYCHAIN" -t identities -f pkcs12 -P "$EXPORT_PASSWORD" -o "$OUT/flurry-release-signing.p12"
    chmod 600 "$OUT/flurry-release-signing.p12"
    echo "Wrote $OUT/flurry-release-signing.p12 and $OUT/flurry-release-signing.password"
    echo "!! KEEP BOTH SAFE, AND APART FROM EACH OTHER. LOSING THIS KEY MEANS EVERY USER RE-GRANTS INPUT MONITORING ONCE: a new key cannot satisfy the old app's requirement." >&2
    exit 0
fi

if [ -f "$KEYCHAIN" ] && [ -f "$DIR/password" ]; then
    security unlock-keychain -p "$(cat "$DIR/password")" "$KEYCHAIN"
    if security find-identity -p codesigning "$KEYCHAIN" | grep -q "$NAME"; then
        echo "$NAME"
        exit 0
    fi
fi

mkdir -p "$DIR"
chmod 700 "$DIR"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
PASSWORD="$(openssl rand -hex 24)"
( umask 077; printf '%s' "$PASSWORD" > "$DIR/password" )

cat > "$WORK/cert.conf" <<CONF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
CONF
openssl req -x509 -newkey rsa:2048 -nodes -days 7300 -config "$WORK/cert.conf" \
    -keyout "$WORK/key.pem" -out "$WORK/cert.pem" >/dev/null 2>&1
# -legacy: the system keychain reads the older PKCS#12 encryption only.
openssl pkcs12 -export -legacy -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -name "$NAME" \
    -out "$WORK/identity.p12" -passout "pass:$PASSWORD" 2>/dev/null \
  || openssl pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -name "$NAME" \
    -out "$WORK/identity.p12" -passout "pass:$PASSWORD"

security delete-keychain "$KEYCHAIN" 2>/dev/null || true
security create-keychain -p "$PASSWORD" "$KEYCHAIN"
security set-keychain-settings "$KEYCHAIN"          # no auto-lock
security unlock-keychain -p "$PASSWORD" "$KEYCHAIN"
security import "$WORK/identity.p12" -k "$KEYCHAIN" -P "$PASSWORD" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple: -s -k "$PASSWORD" "$KEYCHAIN" >/dev/null
# Add it to the search list, keeping what is already there.
{ current_keychains; echo "$KEYCHAIN"; } | sort -u | tr '\n' '\0' | xargs -0 security list-keychains -d user -s

echo "$NAME"
echo "Back it up now: scripts/release-signing.sh --export <folder>. Losing the key means every user re-grants Input Monitoring once." >&2
