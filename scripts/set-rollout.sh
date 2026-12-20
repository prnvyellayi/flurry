#!/bin/sh
# Rewrites only `rollout` in server/public/download/latest.json. 0 halts the rollout. Does not deploy.
#   scripts/set-rollout.sh <0-100> [path to latest.json]
set -eu
cd "$(dirname "$0")/.."
PERCENT="${1:-}"
FILE="${2:-server/public/download/latest.json}"
case "$PERCENT" in ''|*[!0-9]*) echo "rollout: PERCENT must be a whole number from 0 to 100 (make rollout PERCENT=25)" >&2; exit 2 ;; esac
[ "$PERCENT" -le 100 ] || { echo "rollout: PERCENT must be from 0 to 100" >&2; exit 2; }
[ -f "$FILE" ] || { echo "rollout: $FILE does not exist; run make release first" >&2; exit 1; }
python3 - "$FILE" "$PERCENT" <<'PY'
import json, sys
path, percent = sys.argv[1], int(sys.argv[2])
with open(path) as f:
    m = json.load(f)
m["rollout"] = percent
with open(path, "w") as f:
    json.dump(m, f, indent=2)
    f.write("\n")
print(f"{path}: rollout is now {percent}%. Not deployed: deploy the site to publish it.")
PY
