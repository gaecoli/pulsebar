#!/bin/bash
set -euo pipefail

# Quantified Fail-Closed PulseBar Endurance & Leak Soak Gate
# Enforces hard pass/fail thresholds (non-zero exit on any violation or probe failure):
#   - Host PID isolated from `--ui-*` worker PIDs (supports macOS `-psn_*` launch args)
#   - Interval CPU% (computed from cumulative CPU time delta, not lifetime average)
#   - Fail-closed Footprint ceiling (checked every tick AND post-settle), RSS drift, open FD drift
#   - Zero lingering UI workers, zero lingering non-worker child processes, zero KeepAwake assertions, strict 0 leaks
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

case "$SOAK_MINUTES" in ''|*[!0-9]*|0) echo "Invalid SOAK_MINUTES=$SOAK_MINUTES (must be >= 1)" >&2; exit 2 ;; esac
case "$SOAK_INTERVAL" in ''|*[!0-9]*|0) echo "Invalid SOAK_INTERVAL=$SOAK_INTERVAL (must be >= 1)" >&2; exit 2 ;; esac
case "$SOAK_PROFILE" in cycle|idle) ;; *) echo "Invalid SOAK_PROFILE=$SOAK_PROFILE (use cycle or idle)" >&2; exit 2 ;; esac

if [ ! -x "$BIN" ]; then
  echo "PulseBar not found at $BIN — run 'make install-menubar' first." >&2
  exit 1
fi

TMP_DIR=$(mktemp -d)
NOTIFIER="$TMP_DIR/pb_notify"
KEEPAWAKE_TEST_ACTIVE=0
HAD_PREV_KA_CMD=0
PREV_KA_CMD=""

cleanup() {
  if [ "$KEEPAWAKE_TEST_ACTIVE" -eq 1 ] && [ -x "$NOTIFIER" ]; then
    defaults write dev.gaecoli.pulsebar PulseBarKeepAwakeCmd -string "stop" >/dev/null 2>&1 || true
    "$NOTIFIER" "dev.gaecoli.pulsebar.keepAwakeCmd" >/dev/null 2>&1 || true
    sleep 1 || true
  fi
  if [ "$HAD_PREV_KA_CMD" -eq 1 ]; then
    defaults write dev.gaecoli.pulsebar PulseBarKeepAwakeCmd -string "$PREV_KA_CMD" >/dev/null 2>&1 || true
  elif [ "$KEEPAWAKE_TEST_ACTIVE" -eq 1 ] || [ "$HAD_PREV_KA_CMD" -eq 2 ]; then
    defaults delete dev.gaecoli.pulsebar PulseBarKeepAwakeCmd >/dev/null 2>&1 || true
  fi
  rm -rf "$TMP_DIR" || true
}
trap cleanup EXIT

# Pre-compile a tiny C Darwin notifier once (zero per-cycle compiler overhead)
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
  ps -axo pid=,args= | awk -v bin="$BIN" '$2 == bin && (NF == 2 || $3 ~ /^-psn_/) { print $1; exit }'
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

read_fd_count() {
  local p="$1"
  local lines
  lines=$(lsof -p "$p" 2>/dev/null | wc -l | tr -d ' ')
  if [ "${lines:-0}" -lt 2 ]; then
    echo "-1"
  else
    echo $((lines - 1))
  fi
}

read_awake_assertions() {
  local out
  out=$(pmset -g assertions 2>/dev/null) || { echo "-1"; return 0; }
  # Fail closed if pmset exited 0 with empty or unexpected output
  if [ -z "$out" ] || ! printf '%s\n' "$out" | grep -q "Assertion status system-wide:"; then
    echo "-1"
    return 0
  fi
  printf '%s\n' "$out" | grep -c "PulseBar KeepAwake" || true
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
BASE_FDS=$(read_fd_count "$HOST_PID")
if [ "$BASE_FDS" -lt 0 ]; then
  echo "FAIL: lsof could not read baseline FD count for host_pid=$HOST_PID" >&2
  exit 1
fi
PREV_CPU_SEC=$(read_cpu_sec "$HOST_PID")
PREV_TS=$(date +%s)
FAILURES=0

echo "==> PulseBar Quantified Soak Gate: host_pid=$HOST_PID duration=${SOAK_MINUTES}m interval=${SOAK_INTERVAL}s profile=$SOAK_PROFILE"
echo "    Thresholds: footprint<=${MAX_FOOTPRINT_MB}MB rss_drift<=${MAX_RSS_DRIFT_MB}MB fd_drift<=${MAX_FD_DRIFT} idle_cpu<=${MAX_IDLE_CPU_PCT}%"
printf "%-10s %-7s %-8s %-10s %-8s %-6s %-10s\n" "TIME" "WORKERS" "dCPU%" "RSS_MB" "FP_MB" "FDs" "AWAKE_ASRT"

TOTAL_SEC=$((SOAK_MINUTES * 60))
END_TS=$(( $(date +%s) + TOTAL_SEC ))
CYCLE=0

PRE_SOAK_AWAKE=$(read_awake_assertions)
PRE_SOAK_KA_ACTIVE=$(defaults read dev.gaecoli.pulsebar PulseBarKeepAwakeActive 2>/dev/null || echo 0)
CYCLE1_WORKER_SEEN=0

while [ "$(date +%s)" -lt "$END_TS" ]; do
  CYCLE=$((CYCLE + 1))

  if [ "$SOAK_PROFILE" = "cycle" ] && [ $((CYCLE % 4)) -eq 1 ]; then
    open "$APP_PATH" >/dev/null 2>&1 || true
    # Poll up to 5s for UI worker spawn before closing panel (avoids timing race)
    for _ in 1 2 3 4 5 6 7 8 9 10; do
      if [ "$(count_worker_pids)" -ge 1 ]; then
        [ "$CYCLE" -eq 1 ] && CYCLE1_WORKER_SEEN=1
        break
      fi
      sleep 0.5
    done
    sleep 1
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
  FDS=$(read_fd_count "$HOST_PID")
  AWAKE=$(read_awake_assertions)

  printf "%-10s %-7s %-8s %-10s %-8s %-6s %-10s\n" "$(date +%H:%M:%S)" "$WORKERS" "${INTERVAL_CPU}%" "${RSS_MB}MB" "${FP_MB:-ERR}MB" "$FDS" "$AWAKE"

  if [ "$AWAKE" -lt 0 ]; then
    echo "FAIL: pmset assertions probe failed (fail-closed)" >&2
    FAILURES=$((FAILURES + 1))
  fi
  if [ "$SOAK_PROFILE" = "cycle" ] && [ "$CYCLE" -eq 1 ] && [ "$CYCLE1_WORKER_SEEN" -lt 1 ] && [ "$WORKERS" -lt 1 ]; then
    echo "FAIL: cycle profile did not observe a UI worker spawning on panel open" >&2
    FAILURES=$((FAILURES + 1))
  fi

  if [ -z "${FP_MB:-}" ]; then
    echo "FAIL: footprint probe returned empty output (fail-closed)" >&2
    FAILURES=$((FAILURES + 1))
  elif awk -v fp="$FP_MB" -v max="$MAX_FOOTPRINT_MB" 'BEGIN { exit !(fp > max) }'; then
    echo "FAIL: Host footprint ${FP_MB}MB exceeded ceiling ${MAX_FOOTPRINT_MB}MB" >&2
    FAILURES=$((FAILURES + 1))
  fi

  if [ "$FDS" -lt 0 ]; then
    echo "FAIL: lsof probe failed for host_pid=$HOST_PID (fail-closed)" >&2
    FAILURES=$((FAILURES + 1))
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

PRESERVE_EXISTING_KA=0
if [ "${PRE_SOAK_AWAKE:-0}" -gt 0 ] || [ "${PRE_SOAK_KA_ACTIVE:-0}" = "1" ]; then
  PRESERVE_EXISTING_KA=1
fi

if [ "$SOAK_PROFILE" = "cycle" ]; then
  if [ "$PRESERVE_EXISTING_KA" -eq 1 ]; then
    echo "==> Skipping KeepAwake roundtrip to preserve user's existing active KeepAwake session (pre_awake=${PRE_SOAK_AWAKE:-0})"
  else
    echo "==> Exercising KeepAwake assertion create -> release roundtrip..."
    if PREV_KA_CMD=$(defaults read dev.gaecoli.pulsebar PulseBarKeepAwakeCmd 2>/dev/null); then
      HAD_PREV_KA_CMD=1
    else
      HAD_PREV_KA_CMD=2
    fi
    KEEPAWAKE_TEST_ACTIVE=1
    defaults write dev.gaecoli.pulsebar PulseBarKeepAwakeCmd -string "start-auto:30:soak"
    "$NOTIFIER" "dev.gaecoli.pulsebar.keepAwakeCmd"
    sleep 1
    ACTIVE_AWAKE=$(read_awake_assertions)
    if [ "$ACTIVE_AWAKE" -lt 1 ]; then
      echo "FAIL: KeepAwake roundtrip expected >=1 active assertion, got $ACTIVE_AWAKE" >&2
      FAILURES=$((FAILURES + 1))
    fi
    defaults write dev.gaecoli.pulsebar PulseBarKeepAwakeCmd -string "stop"
    "$NOTIFIER" "dev.gaecoli.pulsebar.keepAwakeCmd"
    sleep 1
    KEEPAWAKE_TEST_ACTIVE=0
    if [ "$HAD_PREV_KA_CMD" -eq 1 ]; then
      defaults write dev.gaecoli.pulsebar PulseBarKeepAwakeCmd -string "$PREV_KA_CMD"
    else
      defaults delete dev.gaecoli.pulsebar PulseBarKeepAwakeCmd >/dev/null 2>&1 || true
    fi
    HAD_PREV_KA_CMD=0
  fi
fi

FINAL_WORKERS=$(count_worker_pids)
FINAL_RSS_KB=$(ps -o rss= -p "$HOST_PID" | tr -d ' ')
RSS_DRIFT_MB=$(awk -v a="${BASE_RSS_KB:-0}" -v b="${FINAL_RSS_KB:-0}" 'BEGIN { printf "%.1f", (b - a) / 1024.0 }')
FINAL_FDS=$(read_fd_count "$HOST_PID")
FD_DRIFT=$(( FINAL_FDS - BASE_FDS ))
FINAL_FP_MB=$(read_footprint_mb "$HOST_PID")
FINAL_AWAKE=$(read_awake_assertions)
# Count non-worker direct children (workers are checked separately via FINAL_WORKERS)
NON_WORKER_CHILDREN=$(ps -axo ppid=,args= | awk -v hp="$HOST_PID" -v bin="$BIN" '$1 == hp && !($2 == bin && $3 ~ /^--ui-/) { c++ } END { print c + 0 }')

echo "Summary: host_pid=$HOST_PID final_workers=$FINAL_WORKERS fp=${FINAL_FP_MB:-ERR}MB rss_drift=${RSS_DRIFT_MB}MB fd_drift=$FD_DRIFT awake_assertions=$FINAL_AWAKE child_procs=$NON_WORKER_CHILDREN"

[ "$FINAL_WORKERS" -ne 0 ] && { echo "FAIL: Expected 0 UI workers after idle settle, found $FINAL_WORKERS" >&2; FAILURES=$((FAILURES + 1)); }
if [ "$FINAL_AWAKE" -lt 0 ]; then
  echo "FAIL: Final pmset assertions probe failed (fail-closed)" >&2
  FAILURES=$((FAILURES + 1))
elif [ "$PRESERVE_EXISTING_KA" -eq 1 ]; then
  if [ "$FINAL_AWAKE" -gt "${PRE_SOAK_AWAKE:-0}" ]; then
    echo "FAIL: KeepAwake assertions increased from ${PRE_SOAK_AWAKE:-0} to $FINAL_AWAKE while preserving user session" >&2
    FAILURES=$((FAILURES + 1))
  fi
elif [ "$FINAL_AWAKE" -ne 0 ]; then
  echo "FAIL: Expected 0 leaked KeepAwake assertions, found $FINAL_AWAKE" >&2
  FAILURES=$((FAILURES + 1))
fi
[ "$NON_WORKER_CHILDREN" -ne 0 ] && { echo "FAIL: Expected 0 lingering child processes under host, found $NON_WORKER_CHILDREN" >&2; FAILURES=$((FAILURES + 1)); }
if [ -z "${FINAL_FP_MB:-}" ]; then
  echo "FAIL: Final footprint probe returned empty output" >&2
  FAILURES=$((FAILURES + 1))
elif awk -v fp="$FINAL_FP_MB" -v max="$MAX_FOOTPRINT_MB" 'BEGIN { exit !(fp > max) }'; then
  echo "FAIL: Final host footprint ${FINAL_FP_MB}MB exceeded ceiling ${MAX_FOOTPRINT_MB}MB" >&2
  FAILURES=$((FAILURES + 1))
fi
if [ "$FINAL_FDS" -lt 0 ]; then
  echo "FAIL: Final lsof probe failed" >&2
  FAILURES=$((FAILURES + 1))
elif [ "$FD_DRIFT" -gt "$MAX_FD_DRIFT" ]; then
  echo "FAIL: FD drift $FD_DRIFT exceeded $MAX_FD_DRIFT" >&2
  FAILURES=$((FAILURES + 1))
fi
if awk -v d="$RSS_DRIFT_MB" -v max="$MAX_RSS_DRIFT_MB" 'BEGIN { exit !(d > max) }'; then
  echo "FAIL: RSS drift ${RSS_DRIFT_MB}MB exceeded ${MAX_RSS_DRIFT_MB}MB" >&2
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
