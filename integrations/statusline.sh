#!/bin/sh
# One line for a status bar from `flurry today --json`: "51 wpm · 97% · 23m".
# Prints nothing, and exits 0, when Flurry has no data or is not installed, so the bar stays clean.
# Needs jq. Set FLURRY_BIN to use a particular flurry binary.
FLURRY="${FLURRY_BIN:-flurry}"
command -v "$FLURRY" >/dev/null 2>&1 || exit 0
command -v jq >/dev/null 2>&1 || exit 0
"$FLURRY" today --json 2>/dev/null | jq -r '
    if (.chars // 0) == 0 then empty else
      "\(if .sentences.net_wpm then (.sentences.net_wpm | round | tostring) + " wpm · " else "" end)"
      + "\(if .accuracy then (.accuracy * 100 | round | tostring) + "% · " else "" end)"
      + "\((.active_seconds // 0) / 60 | round)m"
    end' 2>/dev/null
exit 0
