#!/bin/bash

# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title Resume Flurry
# @raycast.mode compact

# Optional parameters:
# @raycast.icon ▶️
# @raycast.packageName Flurry

# Documentation:
# @raycast.description Start measuring typing again after a pause.

. "$(dirname "$0")/find-flurry.sh"
exec "$FLURRY" resume
