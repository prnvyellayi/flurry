# Sourced by the Flurry script commands: sets FLURRY to the flurry command, or stops with a
# message. Raycast runs scripts with a short PATH, so the usual install places are tried too.
# Set FLURRY_BIN to use a particular binary.
FLURRY=""
for candidate in "${FLURRY_BIN:-}" "$(command -v flurry 2>/dev/null)" /opt/homebrew/bin/flurry /usr/local/bin/flurry \
    "$HOME/.local/bin/flurry" /Applications/Flurry.app/Contents/MacOS/flurry "$HOME/Applications/Flurry.app/Contents/MacOS/flurry"; do
    if [ -n "$candidate" ] && [ -x "$candidate" ]; then
        FLURRY="$candidate"
        break
    fi
done
if [ -z "$FLURRY" ]; then
    echo "flurry not found. Install Flurry, or set FLURRY_BIN."
    exit 1
fi
