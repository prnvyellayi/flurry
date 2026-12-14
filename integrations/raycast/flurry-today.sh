#!/bin/bash

# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title Flurry today
# @raycast.mode fullOutput

# Optional parameters:
# @raycast.icon ⌨️
# @raycast.packageName Flurry

# Documentation:
# @raycast.description Today's typing: speed, accuracy, active time and the split by mode.

. "$(dirname "$0")/find-flurry.sh"
exec "$FLURRY" today
