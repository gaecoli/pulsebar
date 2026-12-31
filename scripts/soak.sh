#!/bin/bash
set -euo pipefail

# Quantified PulseBar Endurance & Leak Soak Gate
# Enforces hard pass/fail thresholds (non-zero exit on violation):
#   - Host PID isolated strictly from `--ui-*` worker PIDs
#   - Interval CPU% (computed from cumulative CPU time delta, not lifetime average)
#   - Footprint ceiling, RSS drift ceiling, open FD drift ceiling
#   - Zero leaked child processes, zero leaked auto KeepAwake assertions, zero malloc leaks (`leaks`)
#
# Usage:
#   make soak                                   # default 30m soak
#   SOAK_MINUTES=1 SOAK_INTERVAL=10 make soak   # 1m smoke soak gate

SOAK_MINUTES="${SOAK_MINUTES:-30}"
SOAK_INTERVAL="${SOAK_INTERVAL:-15}"
SOAK_PROFILE="${SOAK_PROFILE:-cycle}"
MAX_FOOTPRINT_MB="${MAX_FOOTPRINT_MB:-24}"
MAX_RSS_DRIFT_MB="${MAX_RSS_DRIFT_MB:-15}"
MAX_FD_DRIFT="${MAX_FD_DRIFT:-16}"
MAX_IDLE_CPU_PCT="${MAX_IDLE_CPU_PCT:-2.0}"
APP_PATH="${PULSEBAR_APP:-/Applications/PulseBar.app}"
BIN="$APP_PATH/Contents/MacOS/PulseBar"

case "$SOAK_MINUTES" in ''|*[!0-9]*) echo "Invalid SOAK_MINUTES=$SOAK_MINUTES" >&2; exit 2 ;; esac
case "$SOAK_INTERVAL" in ''|*[!0-9]*|0) echo "Invalid SOAK_INTERVAL=$SOAK_INTERVAL" >&2; exit 2 ;; esac

if [ ! -x "$BIN" ]; then
  echo "PulseBar not found at $BIN — run 'make install-menubar' first." >&2
  exit 1
fi

TMP_DIR=$(mktemp -d)
NOTIFIER="$TMP_DIR/pb_notify"
cleanup() {
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

# Pre-compile a tiny C Darwin notifier once (zero per-cycle swift compiler overhead)
cat > "$TMP_DIR/notify.c" << 'EOF'
#include <notify.h>
#include <stdio.h>
int main(int argc, char **argv) {
    if (argc < 2) return 1;
    notify_post(argv[1]);
    return 0;
}
EOF
clang -Os "$TMP_DIR/notify.c" -o "$NOTIFIER"

find_host_pid() {
  ps -axo pid=,args= | awk -v bin="$BIN" '$2 == bin && NF == 2 { print $1; exit }'
}

count_worker_pids() {
  ps -axo pid=,args= | awk -v bin="$BIN" '$2 == bin && $3 ~ /^--ui-/ { c++ } END { print c + 0 }'
}

read_cpu_sec() {
  local p="$1"
  local t
  t=$(ps -o time= -p "$p" | tr -d ' ')
  awk -v s="$t" 'BEGIN {
    n = split(s, a, ":");
    if (n == 3) print a[1]*3600 + a[2]*60 + a[3];
    else if (n == 2) print a[1]*60 + a[2];
    else print s + 0;
  }'
}

read_footprint_mb() {
  local p="$1"
  footprint "$p" 2>/dev/null | awk '
    /phys_footprint:/ {
      val = $2; unit = $3;
      if (unit == "KB") printf "%.1f", val / 1024.0;
      else if (unit == "MB") printf "%.1f", val;
      else if (unit == "GB") printf "%.1f", val * 1024.0;
      else printf "%.1f", val / 1048576.0;
      exit;
    }'
}

HOST_PID=$(find_host_pid || true)
if [ -z "$HOST_PID" ]; then
  open -g "$APP_PATH"
  sleep 2
  HOST_PID=$(find_host_pid || true)
fi
if [ -z "$HOST_PID" ]; then
  echo "FAIL: Could not find PulseBar host process." >&2
  exit 1
fi

# Warmup baseline
sleep 2
BASE_RSS_KB=$(ps -o rss= -p "$HOST_PID" | tr -d ' ')
BASE_FDS=$(( $(lsof -p "$HOST_PID" 2>/dev/null | wc -l | tr -d ' ') - 1 ))
PREV_CPU_SEC=$(read_cpu_sec "$HOST_PID")
PREV_TS=$(date +%s)
FAILURES=0

echo "==> PulseBar Quantified Soak Gate: host_pid=$HOST_PID duration=${SOAK_MINUTES}m interval=${SOAK_INTERVAL}s profile=$SOAK_PROFILE"
echo "    Thresholds: footprint<=${MAX_FOOTPRINT_MB}MB rss_drift<=${MAX_RSS_DRIFT_MB}MB fd_drift<=${MAX_FD_DRIFT} idle_cpu<=${MAX_IDLE_CPU_PCT}%"
printf "%-10s %-7s %-8s %-10s %-8s %-6s %-10s\n" "TIME" "WORKERS" "dCPU%" "RSS_MB" "FP_MB" "FDs" "AWAKE_ASRT"

TOTAL_SEC=$((SOAK_MINUTES * 60))
END_TS=$(( $(date +%s) + TOTAL_SEC ))
CYCLE=0

while [ "$(date +%s)" -lt "$END_TS" ]; do
  CYCLE=$((CYCLE + 1))

  if [ "$SOAK_PROFILE" = "cycle" ] && [ $((CYCLE % 4)) -eq 1 ]; then
    open "$APP_PATH" >/dev/null 2>&1 || true
    sleep 3
    "$NOTIFIER" "dev.gaecoli.pulsebar.togglePanel"
  fi

  CUR_HOST=$(find_host_pid || true)
  if [ "$CUR_HOST" != "$HOST_PID" ] || [ -z "$CUR_HOST" ]; then
    echo "FAIL: Host PID changed or exited (expected=$HOST_PID got=${CUR_HOST:-none})" >&2
    exit 1
  fi

  NOW_TS=$(date +%s)
  DT=$(( NOW_TS - PREV_TS ))
  [ "$DT" -lt 1 ] && DT=1
  CUR_CPU_SEC=$(read_cpu_sec "$HOST_PID")
  INTERVAL_CPU=$(awk -v c1="$PREV_CPU_SEC" -v c2="$CUR_CPU_SEC" -v dt="$DT" 'BEGIN { d = c2 - c1; if (d < 0) d = 0; printf "%.2f", (d / dt) * 100.0 }')
  PREV_CPU_SEC="$CUR_CPU_SEC"
  PREV_TS="$NOW_TS"

  WORKERS=$(count_worker_pids)
  RSS_KB=$(ps -o rss= -p "$HOST_PID" | tr -d ' ')
  RSS_MB=$(awk -v k="${RSS_KB:-0}" 'BEGIN { printf "%.1f", k / 1024.0 }')
  FP_MB=$(read_footprint_mb "$HOST_PID")
  FDS=$(( $(lsof -p "$HOST_PID" 2>/dev/null | wc -l | tr -d ' ') - 1 ))
  AWAKE=$(pmset -g assertions 2>/dev/null | grep -c "PulseBar KeepAwake" || true)

  printf "%-10s %-7s %-8s %-10s %-8s %-6s %-10s\n" "$(date +%H:%M:%S)" "$WORKERS" "${INTERVAL_CPU}%" "${RSS_MB}MB" "${FP_MB:-n/a}MB" "$FDS" "$AWAKE"

  if [ -n "${FP_MB:-}" ]; then
    if awk -v fp="$FP_MB" -v max="$MAX_FOOTPRINT_MB" 'BEGIN { exit !(fp > max) }'; then
      echo "FAIL: Host footprint ${FP_MB}MB exceeded ceiling ${MAX_FOOTPRINT_MB}MB" >&2
      FAILURES=$((FAILURES + 1))
    fi
  fi
  if [ "$WORKERS" -eq 0 ]; then
    if awk -v c="$INTERVAL_CPU" -v max="$MAX_IDLE_CPU_PCT" 'BEGIN { exit !(c > max) }'; then
      echo "FAIL: Idle host CPU ${INTERVAL_CPU}% exceeded ${MAX_IDLE_CPU_PCT}%" >&2
      FAILURES=$((FAILURES + 1))
    fi
  fi

  REMAIN=$(( END_TS - $(date +%s) ))
  if [ "$REMAIN" -gt 0 ]; then
    SLEEP_FOR=$SOAK_INTERVAL
    [ "$REMAIN" -lt "$SLEEP_FOR" ] && SLEEP_FOR=$REMAIN
    sleep "$SLEEP_FOR"
  fi
done

echo "==> Post-soak settle (waiting 18s for worker auto-exit)..."
sleep 18

FINAL_WORKERS=$(count_worker_pids)
FINAL_RSS_KB=$(ps -o rss= -p "$HOST_PID" | tr -d ' ')
RSS_DRIFT_MB=$(awk -v a="${BASE_RSS_KB:-0}" -v b="${FINAL_RSS_KB:-0}" 'BEGIN { printf "%.1f", (b - a) / 1024.0 }')
FINAL_FDS=$(( $(lsof -p "$HOST_PID" 2>/dev/null | wc -l | tr -d ' ') - 1 ))
FD_DRIFT=$(( FINAL_FDS - BASE_FDS ))
FINAL_FP_MB=$(read_footprint_mb "$HOST_PID")
FINAL_AWAKE=$(pmset -g assertions 2>/dev/null | grep -c "PulseBar KeepAwake" || true)
ORPHAN_CHILDREN=$(ps -axo ppid=,comm= | awk -v hp="$HOST_PID" '$1 == hp { c++ } END { print c + 0 }')

echo "Summary: host_pid=$HOST_PID final_workers=$FINAL_WORKERS fp=${FINAL_FP_MB:-n/a}MB rss_drift=${RSS_DRIFT_MB}MB fd_drift=$FD_DRIFT awake_assertions=$FINAL_AWAKE child_procs=$ORPHAN_CHILDREN"

[ "$FINAL_WORKERS" -ne 0 ] && { echo "FAIL: Expected 0 UI workers after idle settle, found $FINAL_WORKERS" >&2; FAILURES=$((FAILURES + 1)); }
[ "$FINAL_AWAKE" -ne 0 ] && { echo "FAIL: Expected 0 leaked KeepAwake assertions, found $FINAL_AWAKE" >&2; FAILURES=$((FAILURES + 1)); }
[ "$ORPHAN_CHILDREN" -ne 0 ] && { echo "FAIL: Expected 0 lingering child processes under host, found $ORPHAN_CHILDREN" >&2; FAILURES=$((FAILURES + 1)); }
if awk -v d="$RSS_DRIFT_MB" -v max="$MAX_RSS_DRIFT_MB" 'BEGIN { exit !(d > max) }'; then
  echo "FAIL: RSS drift ${RSS_DRIFT_MB}MB exceeded ${MAX_RSS_DRIFT_MB}MB" >&2
  FAILURES=$((FAILURES + 1))
fi
if [ "$FD_DRIFT" -gt "$MAX_FD_DRIFT" ]; then
  echo "FAIL: FD drift $FD_DRIFT exceeded $MAX_FD_DRIFT" >&2
  FAILURES=$((FAILURES + 1))
fi

LEAKS_OUT=$(leaks "$HOST_PID" 2>&1 || true)
echo "$LEAKS_OUT" | tail -n 3
if ! echo "$LEAKS_OUT" | grep -q "0 leaks for 0 total leaked bytes"; then
  echo "FAIL: leaks check did not report 0 leaks!" >&2
  FAILURES=$((FAILURES + 1))
fi

if [ "$FAILURES" -gt 0 ]; then
  echo "SOAK GATE FAILED ($FAILURES violations)" >&2
  exit 1
fi
echo "SOAK GATE PASSED (0 violations)"
