#!/bin/bash
set -euo pipefail

# Reproducible PulseBar Endurance / Soak Test Harness
# Usage:
#   make soak                         # default 30 min soak
#   SOAK_MINUTES=1 make soak          # quick 1 min CI/local smoke soak
#   SOAK_PROFILE=cycle SOAK_MINUTES=5 ./scripts/soak.sh

SOAK_MINUTES="${SOAK_MINUTES:-30}"
SOAK_INTERVAL="${SOAK_INTERVAL:-15}"
SOAK_PROFILE="${SOAK_PROFILE:-cycle}"
APP_PATH="${PULSEBAR_APP:-/Applications/PulseBar.app}"
BIN="$APP_PATH/Contents/MacOS/PulseBar"

if [ ! -x "$BIN" ]; then
  echo "PulseBar not found at $BIN — run 'make install-menubar' first." >&2
  exit 1
fi

PID=$(pgrep -x PulseBar | head -n 1 || true)
if [ -z "$PID" ]; then
  open -g "$APP_PATH"
  sleep 2
  PID=$(pgrep -x PulseBar | head -n 1 || true)
fi

if [ -z "$PID" ]; then
  echo "Failed to launch PulseBar." >&2
  exit 1
fi

TOTAL_SEC=$((SOAK_MINUTES * 60))
END_TS=$(( $(date +%s) + TOTAL_SEC ))
CYCLE=0

echo "==> PulseBar Soak Test: PID=$PID, duration=${SOAK_MINUTES}m, interval=${SOAK_INTERVAL}s, profile=${SOAK_PROFILE}"
printf "%-10s %-6s %-8s %-10s %-6s %-8s %-10s\n" "TIME" "PROCS" "CPU%" "RSS_MB" "FDs" "FP" "AWAKE_ASRT"

while [ "$(date +%s)" -lt "$END_TS" ]; do
  CYCLE=$((CYCLE + 1))

  if [ "$SOAK_PROFILE" = "cycle" ] && [ $((CYCLE % 4)) -eq 1 ]; then
    # Open panel via reopen, hold 3s, then toggle closed via Darwin notification
    open "$APP_PATH" >/dev/null 2>&1 || true
    sleep 3
    swift -e 'import Foundation; CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName("dev.gaecoli.pulsebar.togglePanel" as CFString), nil, nil, true)' >/dev/null 2>&1 || true
  fi

  PID=$(pgrep -x PulseBar | head -n 1 || true)
  if [ -z "$PID" ]; then
    echo "ERROR: PulseBar host exited unexpectedly!" >&2
    exit 1
  fi

  PROCS=$(pgrep -x PulseBar | wc -l | tr -d ' ')
  CPU=$(ps -o %cpu= -p "$PID" | tr -d ' ')
  RSS_KB=$(ps -o rss= -p "$PID" | tr -d ' ')
  RSS_MB=$(awk "BEGIN {printf \"%.1f\", ${RSS_KB:-0}/1024}")
  FDS=$(lsof -p "$PID" 2>/dev/null | wc -l | tr -d ' ')
  FP=$(footprint "$PID" 2>/dev/null | awk '/phys_footprint:/ {print $2 $3; exit}')
  AWAKE=$(pmset -g assertions 2>/dev/null | grep -c "PulseBar KeepAwake" || true)

  printf "%-10s %-6s %-8s %-10s %-6s %-8s %-10s\n" "$(date +%H:%M:%S)" "$PROCS" "${CPU}%" "${RSS_MB}MB" "$FDS" "${FP:-n/a}" "$AWAKE"
  sleep "$SOAK_INTERVAL"
done

echo "==> Final leak check (waiting 18s for any UI worker auto-exit)..."
sleep 18
FINAL_PROCS=$(pgrep -x PulseBar | wc -l | tr -d ' ')
FINAL_AWAKE=$(pmset -g assertions 2>/dev/null | grep -c "PulseBar KeepAwake" || true)
echo "Final PulseBar processes: $FINAL_PROCS (expected 1)"
echo "Final PulseBar KeepAwake assertions: $FINAL_AWAKE (expected 0 unless manually enabled)"
footprint "$PID" 2>/dev/null | grep -E "Footprint:|phys_footprint" || true
leaks "$PID" 2>/dev/null | tail -n 3 || true
