#!/bin/bash

# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title PulseBar Purge Preview
# @raycast.mode fullOutput

# Optional parameters:
# @raycast.icon 🧹
# @raycast.packageName PulseBar

BIN="$(command -v pulsebar || echo /Applications/PulseBar.app/Contents/MacOS/PulseBar)"
exec "$BIN" purge --dry-run
