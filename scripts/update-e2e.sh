#!/bin/bash
# End-to-end proof of `flurry update`, entirely in a scratch folder with throwaway signing identities.
#
#   E2E_ROOT=/some/scratch/folder scripts/update-e2e.sh
#
# E2E_ROOT must be a path without spaces. Nothing outside it is touched: not /Applications/Flurry.app, not
# ~/Library/Application Support/Flurry, not the real spool, not your login keychain. The two throwaway
# identities have their own names, keychain files and folders under E2E_ROOT (the overrides of
# scripts/release-signing.sh), are added to your keychain search list only while the script runs, and are
# removed on exit. The script prints your keychain list before and after and fails if they differ.
#
# What it builds: version A (0.8.1) and version B (0.9.0) of the app, under a scratch bundle identifier
# (app.flurry.Flurry.e2e), so it can never collide with an installed Flurry. B is also built signed by a
# DIFFERENT throwaway identity and ad hoc. B is served from a local HTTP server on 127.0.0.1.
#
# NOT exercised: the agent's quit and relaunch, and its own scheduling. Running an agent here would open an
# onboarding window and sit one click from the Input Monitoring prompt, so with no agent running the swap is
# followed by the new CLI opening the database once (the spec's "no agent" path). The script says so.
#
# Test hook: FLURRY_UPDATE_TEST_FORCE_MISMATCH=1 makes the post-update stats comparison fail.
#
# Prints `ALL N CHECKS PASSED`, or says which checks failed and exits 1.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd)"
ROOT="${E2E_ROOT:-}"
[ -n "$ROOT" ] || { echo "update-e2e: set E2E_ROOT to a scratch folder (no spaces in the path)" >&2; exit 2; }
case "$ROOT" in *" "*) echo "update-e2e: E2E_ROOT must not contain spaces" >&2; exit 2 ;; esac
case "$ROOT" in /*) ;; *) echo "update-e2e: E2E_ROOT must be an absolute path" >&2; exit 2 ;; esac
mkdir -p "$ROOT"

N=0
FAILED=0
FAILURES=""
pass() { N=$((N + 1)); echo "PASS [$N] $1"; }
fail() { N=$((N + 1)); FAILED=$((FAILED + 1)); FAILURES="$FAILURES
  [$N] $1"; echo "FAIL [$N] $1${2:+  ($2)}"; }
# check "name" cmd args...   passes when the command succeeds
check() { local name="$1"; shift; if "$@" >/dev/null 2>&1; then pass "$name"; else fail "$name" "command failed: $*"; fi; }

KEYCHAINS_BEFORE="$(security list-keychains -d user)"
echo "== keychain search list BEFORE"
echo "$KEYCHAINS_BEFORE"

# ---------------------------------------------------------------- throwaway identities
ID1_NAME="Flurry E2E Release Signing"
ID2_NAME="Flurry E2E Other Signing"
id1() { FLURRY_SIGNING_NAME="$ID1_NAME" FLURRY_SIGNING_DIR="$ROOT/signing-main" FLURRY_SIGNING_KEYCHAIN="$ROOT/keychains/e2e-main.keychain-db" "$REPO/scripts/release-signing.sh" "$@"; }
id2() { FLURRY_SIGNING_NAME="$ID2_NAME" FLURRY_SIGNING_DIR="$ROOT/signing-other" FLURRY_SIGNING_KEYCHAIN="$ROOT/keychains/e2e-other.keychain-db" "$REPO/scripts/release-signing.sh" "$@"; }
SERVER_PID=""
cleanup() {
    [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null
    chmod -R u+w "$ROOT" 2>/dev/null
    id1 --remove >/dev/null 2>&1
    id2 --remove >/dev/null 2>&1
}
trap cleanup EXIT

mkdir -p "$ROOT/keychains"
echo "== making the throwaway identities"
id1 >/dev/null 2>"$ROOT/id1.log" || { echo "update-e2e: could not make the first identity: $(cat "$ROOT/id1.log")" >&2; exit 1; }
id2 >/dev/null 2>"$ROOT/id2.log" || { echo "update-e2e: could not make the second identity: $(cat "$ROOT/id2.log")" >&2; exit 1; }

# ---------------------------------------------------------------- builds
E2E_BUNDLE_ID="app.flurry.Flurry.e2e"
build() {  # build <dir> <version> <build> <identity name | -> <keychain | ''>
    local dir="$1" version="$2" number="$3" identity="$4" keychain="$5"
    mkdir -p "$dir"
    ( cd "$REPO" && FLURRY_APP_DIR="$dir" FLURRY_VERSION="$version" FLURRY_BUILD="$number" FLURRY_BUNDLE_ID="$E2E_BUNDLE_ID" \
        FLURRY_SKIP_EXTENSION=1 FLURRY_SIGN_IDENTITY="$identity" FLURRY_SIGN_KEYCHAIN="$keychain" ./scripts/bundle.sh ) >"$dir.log" 2>&1 \
        || { echo "update-e2e: building $dir failed; see $dir.log" >&2; tail -5 "$dir.log" >&2; exit 1; }
}
KC1="$ROOT/keychains/e2e-main.keychain-db"
KC2="$ROOT/keychains/e2e-other.keychain-db"
echo "== building A (0.8.1) and the B variants (0.9.0): signed alike, signed by another identity, ad hoc"
build "$ROOT/build-A" 0.8.1 1 "$ID1_NAME" "$KC1"
build "$ROOT/build-B" 0.9.0 2 "$ID1_NAME" "$KC1"
build "$ROOT/build-B-other" 0.9.0 2 "$ID2_NAME" "$KC2"
build "$ROOT/build-B-adhoc" 0.9.0 2 "-" ""
# A build whose bundle says 0.9.0 but is published as 0.9.5.
for V in B B-other B-adhoc; do
    ( cd "$ROOT/build-$V" && ditto -c -k --keepParent Flurry.app Flurry-$V.zip )
done
( cd "$ROOT/build-A" && ditto -c -k --keepParent Flurry.app Flurry-A.zip )

version_of() { plutil -extract CFBundleShortVersionString raw -o - "$1/Contents/Info.plist" 2>/dev/null; }

failed_has_090() { python3 -c 'import json,sys; sys.exit(0 if "0.9.0" in json.load(open(sys.argv[1]))["failed_versions"] else 1)' "$1"; }

# ---------------------------------------------------------------- the website
WWW="$ROOT/www"
mkdir -p "$WWW/download"
PORT="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')"
python3 -m http.server "$PORT" --bind 127.0.0.1 --directory "$WWW" >"$ROOT/http.log" 2>&1 &
SERVER_PID=$!
BASE="http://127.0.0.1:$PORT"
sleep 1
publish() {  # publish <zip> <rollout> [version to claim]
    cp -f "$1" "$WWW/download/Flurry.zip"
    ROLLOUT="$2" RELEASE_NOTES="Faster startup. Fixes a rare crash." "$REPO/scripts/make-manifest.sh" "$WWW/download/Flurry.zip" "$WWW/download/latest.json" >/dev/null
    if [ -n "${3:-}" ]; then
        python3 - "$WWW/download/latest.json" "$3" <<'PY'
import json, sys
p, v = sys.argv[1], sys.argv[2]
m = json.load(open(p)); m["version"] = v
json.dump(m, open(p, "w"), indent=2)
PY
    fi
}

# ---------------------------------------------------------------- one scenario = one fresh install and data folder
SEED="$ROOT/seed/flurry.sqlite"
mkdir -p "$ROOT/seed"
( cd "$REPO" && .build/debug/flurry-dev simulate "$SEED" 10 ) >"$ROOT/simulate.log" 2>&1 || { echo "update-e2e: flurry-dev simulate failed" >&2; cat "$ROOT/simulate.log" >&2; exit 1; }
sqlite3 "$SEED" "PRAGMA wal_checkpoint(TRUNCATE);" >/dev/null

S=""; APPS=""; DATA=""; DB=""; APP=""
scenario() {
    S="$ROOT/run-$1"
    APPS="$S/apps"; DATA="$S/data"; DB="$DATA/flurry.sqlite"; APP="$APPS/Flurry.app"
    mkdir -p "$APPS" "$DATA" "$S/spool"
    ditto "$ROOT/build-A/Flurry.app" "$APP"
    cp "$SEED" "$DB"
    chmod 600 "$DB"
}
F() {
    env FLURRY_DB="$DB" FLURRY_SPOOL="$S/spool" FLURRY_APP="$APP" FLURRY_UPDATE_BASE="$BASE" "$APP/Contents/MacOS/flurry" "$@"
}
fp() {
    sqlite3 "$1" "select 'hourly',count(*),total(active_s),total(chars),total(clean_words),total(deleted) from hourly;
                  select 'keys',count(*),total(presses),total(errors),total(cost_s) from key_stats;
                  select 'bigrams',count(*),total(count),total(errors),total(cost_s) from bigram_stats;
                  select 'bursts',count(*),total(duration_s),total(chars) from bursts;"
}

# ---------------------------------------------------------------- 1. A -> B
echo "== 1. update A to B, signed by the same identity"
scenario happy
publish "$ROOT/build-B/Flurry-B.zip" 100
BEFORE="$(fp "$DB")"
[ -n "$BEFORE" ] && pass "the simulated database holds stats to protect" || fail "the simulated database holds stats to protect"
F update check --json >"$S/check.json" 2>&1
check "check sees 0.9.0 as newer" grep -q '"newer" : true' "$S/check.json"
F update --yes >"$S/update.out" 2>&1; RC=$?
cat "$S/update.out"
[ "$RC" = 0 ] && [ "$(version_of "$APP")" = "0.9.0" ] && pass "update A to B succeeds (installed app is now 0.9.0)" || fail "update A to B succeeds" "exit $RC, version $(version_of "$APP")"
AFTER="$(fp "$DB")"
[ "$BEFORE" = "$AFTER" ] && pass "the stats fingerprint is identical after the update" || fail "the stats fingerprint is identical after the update" "before: $BEFORE / after: $AFTER"
BK="$(ls "$DATA"/backups/flurry-before-0.9.0-*.sqlite 2>/dev/null | head -1)"
[ -n "$BK" ] && pass "a backup exists in backups/" || fail "a backup exists in backups/"
[ -n "$BK" ] && [ "$(fp "$BK")" = "$BEFORE" ] && pass "the backup holds exactly the stats from before" || fail "the backup holds exactly the stats from before"
[ "$(version_of "$DATA/updates/previous/Flurry.app")" = "0.8.1" ] && pass "the old app is kept in updates/previous" || fail "the old app is kept in updates/previous"
DR_A="$(codesign -d -r- "$ROOT/build-A/Flurry.app" 2>&1 | grep 'designated =>')"
DR_B="$(codesign -d -r- "$ROOT/build-B/Flurry.app" 2>&1 | grep 'designated =>')"
[ -n "$DR_A" ] && [ "$DR_A" = "$DR_B" ] && pass "the designated requirement of A and B is the same" || fail "the designated requirement of A and B is the same" "A: $DR_A / B: $DR_B"
case "$DR_A" in *cdhash*) fail "the designated requirement is an identity, not a code hash" "$DR_A" ;; *) pass "the designated requirement is an identity, not a code hash" ;; esac
check "the installed B satisfies A's requirement (codesign -R)" codesign --verify -R="$(echo "$DR_A" | sed 's/^designated => //')" "$APP"
F update status --json >"$S/status.json" 2>&1
check "update status records the install" grep -q '"installed_version" : "0.9.0"' "$S/status.json"
F update >"$S/again.out" 2>&1; RC=$?
[ "$RC" = 0 ] && grep -q "up to date" "$S/again.out" && pass "a second update says it is up to date" || fail "a second update says it is up to date" "$(cat "$S/again.out")"

# ---------------------------------------------------------------- 2. tampered zip
echo "== 2. a tampered zip is refused by its hash"
scenario tamper
publish "$ROOT/build-B/Flurry-B.zip" 100
cp -f "$ROOT/build-B/Flurry-B.zip" "$S/tampered.zip"
printf 'x' >> "$S/tampered.zip"
cp -f "$S/tampered.zip" "$WWW/download/Flurry.zip"
F update --yes >"$S/out" 2>&1; RC=$?
cat "$S/out"
[ "$RC" != 0 ] && grep -qi "sha-256\|size\|bytes" "$S/out" && [ "$(version_of "$APP")" = "0.8.1" ] && pass "a tampered zip is refused (size or hash), the app is unchanged" || fail "a tampered zip is refused" "exit $RC"
# Same size, different bytes: only the hash can catch it.
python3 - "$ROOT/build-B/Flurry-B.zip" "$WWW/download/Flurry.zip" <<'PY'
import sys
d = bytearray(open(sys.argv[1], "rb").read()); d[100] ^= 0xFF
open(sys.argv[2], "wb").write(bytes(d))
PY
F update --yes >"$S/out2" 2>&1; RC=$?
cat "$S/out2"
[ "$RC" != 0 ] && grep -q "SHA-256" "$S/out2" && [ "$(version_of "$APP")" = "0.8.1" ] && pass "a same-size tampered zip is refused by its SHA-256" || fail "a same-size tampered zip is refused by its SHA-256" "exit $RC"
[ ! -e "$DATA/updates/staged/0.9.0" ] && pass "the refused download was deleted" || fail "the refused download was deleted"

# ---------------------------------------------------------------- 3. another identity
echo "== 3. a zip signed by a DIFFERENT identity is refused by --auto"
scenario other
publish "$ROOT/build-B-other/Flurry-B-other.zip" 100
F update --auto >"$S/out" 2>&1; RC=$?
cat "$S/out"
[ "$RC" != 0 ] && [ "$(version_of "$APP")" = "0.8.1" ] && pass "a zip signed by another identity is refused by --auto" || fail "a zip signed by another identity is refused by --auto" "exit $RC, version $(version_of "$APP")"
grep -q "not signed by the same identity" "$S/out" && pass "the refusal says it was not signed by the same identity" || fail "the refusal says it was not signed by the same identity"
F update status --json >"$S/st.json" 2>&1
failed_has_090 "$S/st.json" && pass "the failed version is recorded (failed_versions holds 0.9.0)" || fail "the failed version is recorded (failed_versions holds 0.9.0)"
F update --auto >"$S/out3" 2>&1; RC=$?
[ "$RC" = 0 ] && [ "$(version_of "$APP")" = "0.8.1" ] && pass "a failed version is not retried by --auto" || fail "a failed version is not retried by --auto" "exit $RC"
# The manual command applies the same full check when the running app is signed.
F update --yes >"$S/out4" 2>&1; RC=$?
[ "$RC" != 0 ] && [ "$(version_of "$APP")" = "0.8.1" ] && pass "flurry update by hand also refuses another identity" || fail "flurry update by hand also refuses another identity" "exit $RC"

# ---------------------------------------------------------------- 4. ad hoc B
echo "== 4. an ad-hoc B is refused by --auto"
scenario adhoc
publish "$ROOT/build-B-adhoc/Flurry-B-adhoc.zip" 100
F update --auto >"$S/out" 2>&1; RC=$?
cat "$S/out"
[ "$RC" != 0 ] && [ "$(version_of "$APP")" = "0.8.1" ] && pass "an ad-hoc B is refused by --auto" || fail "an ad-hoc B is refused by --auto" "exit $RC, version $(version_of "$APP")"

# ---------------------------------------------------------------- 5. downgrade, and a lying manifest
echo "== 5. a downgrade is refused"
scenario downgrade
publish "$ROOT/build-B/Flurry-B.zip" 100 0.7.0
F update --yes >"$S/out" 2>&1; RC=$?
cat "$S/out"
[ "$RC" = 0 ] && grep -q "up to date" "$S/out" && [ "$(version_of "$APP")" = "0.8.1" ] && pass "a manifest offering 0.7.0 over 0.8.1 installs nothing" || fail "a downgrade is refused" "exit $RC"
F update --auto >"$S/out2" 2>&1
[ "$(version_of "$APP")" = "0.8.1" ] && pass "--auto does not downgrade either" || fail "--auto does not downgrade either"
scenario liar
publish "$ROOT/build-B/Flurry-B.zip" 100 0.9.5
F update --yes >"$S/out" 2>&1; RC=$?
cat "$S/out"
[ "$RC" != 0 ] && grep -q "version is 0.9.0, not 0.9.5" "$S/out" && [ "$(version_of "$APP")" = "0.8.1" ] && pass "a bundle whose version differs from the manifest's is refused" || fail "a bundle whose version differs from the manifest's is refused" "exit $RC"

# ---------------------------------------------------------------- 6. rollout 0
echo "== 6. rollout 0 stops the automatic path; flurry update by hand still works"
scenario rollout
publish "$ROOT/build-B/Flurry-B.zip" 0
F update --auto >"$S/out" 2>&1; RC=$?
[ "$RC" = 0 ] && [ "$(version_of "$APP")" = "0.8.1" ] && pass "rollout 0: --auto installs nothing" || fail "rollout 0: --auto installs nothing" "exit $RC, version $(version_of "$APP")"
F update status --json >"$S/st.json" 2>&1
grep -q "not offered to this Mac yet" "$S/st.json" && pass "rollout 0: the status says why" || fail "rollout 0: the status says why"
BUCKET="$(cat "$DATA/updates/bucket" 2>/dev/null)"
[ -n "$BUCKET" ] && [ "$BUCKET" -ge 1 ] && [ "$BUCKET" -le 100 ] && pass "this Mac's rollout bucket ($BUCKET) is 1 to 100 and was kept" || fail "this Mac's rollout bucket is 1 to 100 and was kept" "$BUCKET"
F update --yes >"$S/out2" 2>&1; RC=$?
[ "$RC" = 0 ] && [ "$(version_of "$APP")" = "0.9.0" ] && pass "rollout 0: flurry update by hand installs it" || fail "rollout 0: flurry update by hand installs it" "exit $RC"
scenario rollout100
publish "$ROOT/build-B/Flurry-B.zip" 100
F update --auto >"$S/out" 2>&1; RC=$?
[ "$RC" = 0 ] && [ "$(version_of "$APP")" = "0.9.0" ] && pass "rollout 100: --auto installs, quietly" || fail "rollout 100: --auto installs, quietly" "exit $RC, version $(version_of "$APP")"
[ ! -s "$S/out" ] && pass "--auto is silent when it succeeds" || fail "--auto is silent when it succeeds" "$(cat "$S/out")"

# ---------------------------------------------------------------- 7. unwritable app folder
echo "== 7. an unwritable app folder stops cleanly"
scenario unwritable
publish "$ROOT/build-B/Flurry-B.zip" 100
chmod 555 "$APPS"
F update --yes >"$S/out" 2>&1; RC=$?
chmod 755 "$APPS"
cat "$S/out"
[ "$RC" != 0 ] && grep -q "not writable" "$S/out" && [ "$(version_of "$APP")" = "0.8.1" ] && pass "an unwritable app folder stops before changing anything, and says what to do" || fail "an unwritable app folder stops cleanly" "exit $RC"
ls "$DATA"/backups/*.sqlite >/dev/null 2>&1 && fail "no backup is made when the update cannot start" || pass "no backup is made when the update cannot start"

# ---------------------------------------------------------------- 8. forced mismatch
echo "== 8. a forced fingerprint mismatch restores the backup and the old app"
scenario mismatch
publish "$ROOT/build-B/Flurry-B.zip" 100
BEFORE="$(fp "$DB")"
FLURRY_UPDATE_TEST_FORCE_MISMATCH=1 F update --yes >"$S/out" 2>&1; RC=$?
cat "$S/out"
[ "$RC" != 0 ] && grep -q "FAILED and was rolled back" "$S/out" && pass "a forced mismatch fails loudly" || fail "a forced mismatch fails loudly" "exit $RC"
[ "$(version_of "$APP")" = "0.8.1" ] && pass "the old app is back after the mismatch" || fail "the old app is back after the mismatch" "version $(version_of "$APP")"
[ "$(fp "$DB")" = "$BEFORE" ] && pass "the stats are unchanged after the rollback" || fail "the stats are unchanged after the rollback"
F update status --json >"$S/st.json" 2>&1
failed_has_090 "$S/st.json" && pass "the rolled-back version is recorded as failed" || fail "the rolled-back version is recorded as failed"
check "the restored old app still verifies" codesign --verify --strict --deep "$APP"

# ---------------------------------------------------------------- 9. newer schema
echo "== 9. a database from a newer Flurry is refused by the older build"
scenario schema
sqlite3 "$DB" "PRAGMA user_version = 99;" >/dev/null
F today >"$S/out" 2>&1; RC=$?
cat "$S/out"
[ "$RC" != 0 ] && grep -q "written by a newer Flurry" "$S/out" && grep -q "update Flurry" "$S/out" && pass "an older build refuses a newer-schema database, saying to update Flurry" || fail "an older build refuses a newer-schema database" "exit $RC"
[ "$(sqlite3 "$DB" 'PRAGMA user_version;')" = "99" ] && pass "and leaves it untouched (user_version is still 99)" || fail "and leaves it untouched"
publish "$ROOT/build-B/Flurry-B.zip" 100
F update --yes >"$S/out2" 2>&1; RC=$?
[ "$RC" != 0 ] && [ "$(version_of "$APP")" = "0.8.1" ] && pass "an update will not start on a newer-schema database" || fail "an update will not start on a newer-schema database" "exit $RC"

# ---------------------------------------------------------------- 10. settings
echo "== 10. automatic updates on and off"
scenario settings
F update off >"$S/out" 2>&1
F update status --json >"$S/st.json" 2>&1
grep -q '"auto_update" : false' "$S/st.json" && pass "flurry update off turns the automatic update off" || fail "flurry update off turns the automatic update off"
F update on >"$S/out" 2>&1
F update status --json >"$S/st.json" 2>&1
grep -q '"auto_update" : true' "$S/st.json" && pass "flurry update on turns it back on" || fail "flurry update on turns it back on"
F status --json >"$S/st2.json" 2>&1
grep -q '"auto_update"' "$S/st2.json" && pass "flurry status --json reports the update setting" || fail "flurry status --json reports the update setting"

echo
echo "== SKIPPED (not exercised here)"
echo "   The agent's quit and relaunch during a swap, its 5-minute-after-launch and daily schedule, its idle wait,"
echo "   its notifications and panel lines, and the Input Monitoring grant surviving an update. Running an agent"
echo "   here would show an onboarding window and sit one click from the Input Monitoring prompt."

# ---------------------------------------------------------------- the identities and the keychain list
cleanup
trap - EXIT
SERVER_PID=""
KEYCHAINS_AFTER="$(security list-keychains -d user)"
echo "== keychain search list AFTER"
echo "$KEYCHAINS_AFTER"
if [ "$KEYCHAINS_BEFORE" = "$KEYCHAINS_AFTER" ]; then pass "the keychain search list is identical before and after"; else fail "the keychain search list is identical before and after"; fi
[ ! -e "$KC1" ] && [ ! -e "$KC2" ] && pass "the throwaway keychain files are gone" || fail "the throwaway keychain files are gone"

echo
if [ "$FAILED" = 0 ]; then
    echo "ALL $N CHECKS PASSED"
    exit 0
fi
echo "FAILED: $FAILED of $N checks failed:$FAILURES" >&2
exit 1
