#!/bin/bash

# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title Pause Flurry for 1 hour
# @raycast.mode compact

# Optional parameters:
# @raycast.icon ⏸️
# @raycast.packageName Flurry

# Documentation:
# @raycast.description Stop measuring typing for one hour. Capture resumes by itself.

. "$(dirname "$0")/find-flurry.sh"
exec "$FLURRY" pause 1h
