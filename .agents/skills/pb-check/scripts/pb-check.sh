#!/bin/bash
set -euo pipefail

# PulseBar Ultimate Check — Automated Performance, Regression, Dead-Code & Privacy Audit
# Zero mutation to real ledger or ~/Library/Preferences.

REPO="${PULSEBAR_REPO:-/Users/guyu/orca/projects/pulsebar}"
APP="${PULSEBAR_APP:-/Applications/PulseBar.app}"
BIN="$APP/Contents/MacOS/PulseBar"
QUICK=0
for arg in "$@"; do
  case "$arg" in
    --quick) QUICK=1 ;;
  esac
done

cd "$REPO"

echo "========================================================================"
echo "  PulseBar Ultimate Check (/pb-check) — $(date '+%Y-%m-%d %H:%M:%S')"
echo "========================================================================"

PASS_COUNT=0
WARN_COUNT=0
FAIL_COUNT=0

mark_pass() { PASS_COUNT=$((PASS_COUNT + 1)); printf "[PASS] %s\n" "$1"; }
mark_warn() { WARN_COUNT=$((WARN_COUNT + 1)); printf "[WARN] %s\n" "$1"; }
mark_fail() { FAIL_COUNT=$((FAIL_COUNT + 1)); printf "[FAIL] %s\n" "$1"; }

# ------------------------------------------------------------------------
# 1. Version & Release Alignment
# ------------------------------------------------------------------------
echo ""
echo "── 1. Version & Git Alignment ──"
REPO_VER="$(tr -d '[:space:]' < VERSION)"
CASK_VER="$(sed -nE 's/^[[:space:]]*version "([^"]+)"/\1/p' Casks/pulsebar.rb | head -n 1)"
CL_VER="$(sed -nE 's/^## \[v([^]]+)\].*/\1/p' CHANGELOG.md | head -n 1)"
DOCS_VER="$(sed -nE 's/.*PulseBar.*v([0-9]+\.[0-9]+\.[0-9]+).*/\1/p' docs/index.html | head -n 1)"
APP_VER="missing"
if [ -f "$APP/Contents/Info.plist" ]; then
  APP_VER="$(defaults read "$APP/Contents/Info.plist" CFBundleShortVersionString 2>/dev/null || echo unknown)"
fi

echo "  VERSION=$REPO_VER | Cask=$CASK_VER | CHANGELOG=$CL_VER | docs=$DOCS_VER | Installed=$APP_VER"
if [ "$REPO_VER" = "$CASK_VER" ] && [ "$REPO_VER" = "$CL_VER" ] && [ "$REPO_VER" = "$DOCS_VER" ]; then
  mark_pass "Repo version alignment ($REPO_VER)"
else
  mark_warn "Version drift detected (VERSION=$REPO_VER Cask=$CASK_VER CHANGELOG=$CL_VER docs=$DOCS_VER)"
fi
if [ "$APP_VER" = "$REPO_VER" ]; then
  mark_pass "Installed /Applications/PulseBar.app matches VERSION ($APP_VER)"
else
  mark_warn "Installed app version ($APP_VER) differs from repo VERSION ($REPO_VER)"
fi

DIRTY="$(git status --short | wc -l | tr -d ' ')"
echo "  Git HEAD: $(git rev-parse --short HEAD) | dirty files: $DIRTY"

# ------------------------------------------------------------------------
# 2. Isolated Test Suite & Zero Preferences Pollution
# ------------------------------------------------------------------------
echo ""
echo "── 2. Isolated Regression Tests & Preferences Hygiene ──"
PREFS_BEFORE="$(ls -1 ~/Library/Preferences 2>/dev/null | wc -l | tr -d ' ')"
TEST_LOG="$(mktemp /tmp/pb-check-tests.XXXXXX)"
trap 'rm -f "$TEST_LOG"' EXIT

if make test >"$TEST_LOG" 2>&1 && ./menubar/build/pulsebar-tests --incremental-regressions >>"$TEST_LOG" 2>&1; then
  MAIN_LINE="$(grep 'PulseBar Tests:' "$TEST_LOG" | tail -n 1)"
  INC_LINE="$(grep 'Incremental regressions:' "$TEST_LOG" | tail -n 1)"
  mark_pass "$MAIN_LINE | $INC_LINE"
else
  mark_fail "Test suite failed (tail follows)"
  tail -n 20 "$TEST_LOG"
fi

PREFS_AFTER="$(ls -1 ~/Library/Preferences 2>/dev/null | wc -l | tr -d ' ')"
if [ "$PREFS_BEFORE" = "$PREFS_AFTER" ]; then
  mark_pass "Zero ~/Library/Preferences pollution ($PREFS_BEFORE -> $PREFS_AFTER)"
else
  mark_fail "~/Library/Preferences count changed ($PREFS_BEFORE -> $PREFS_AFTER)"
fi

# ------------------------------------------------------------------------
# 3. Chrome Privacy Shield (MV3) Static Verification
# ------------------------------------------------------------------------
echo ""
echo "── 3. Chrome Privacy Shield (MV3) ──"
if python3 - <<'PY'
import json, glob, pathlib, sys
ok = True
for p in sorted(glob.glob("chrome-ext/*.json")):
    try:
        json.load(open(p))
    except Exception as e:
        print(f"  Invalid JSON {p}: {e}")
        ok = False
m_text = pathlib.Path("chrome-ext/manifest.json").read_text()
m = json.loads(m_text)
perms = set(m.get("permissions", []))
if "9199" in m_text or m.get("host_permissions"):
    print("  manifest.json still references 9199 or host_permissions")
    ok = False
if "nativeMessaging" not in perms or "declarativeNetRequest" not in perms or not m.get("key"):
    print("  manifest.json missing nativeMessaging / declarativeNetRequest / deterministic key")
    ok = False
bridge = pathlib.Path("chrome-ext/bridge.js").read_text()
if "dataset.pb" in bridge:
    print("  bridge.js leaks data-pb-* DOM attributes")
    ok = False
rules = json.loads(pathlib.Path("chrome-ext/rules_local_shield.json").read_text())
if len(rules) < 6:
    print("  rules_local_shield.json has too few anti-scan rules")
    ok = False
sys.exit(0 if ok else 1)
PY
then
  mark_pass "chrome-ext JSON, zero-9199, zero-DOM-leak & anti-scan DNR rules valid"
else
  mark_fail "chrome-ext static checks failed"
fi

if command -v node >/dev/null 2>&1; then
  JS_OK=1
  for f in chrome-ext/*.js; do
    if ! node --check "$f" 2>/dev/null; then
      echo "  JS syntax error: $f"
      JS_OK=0
    fi
  done
  if [ "$JS_OK" = "1" ]; then
    mark_pass "All chrome-ext/*.js pass node --check"
  else
    mark_fail "chrome-ext JS syntax error"
  fi
fi

# ------------------------------------------------------------------------
# 4. Static Code Hygiene, Dead-Code & Visual Discipline Scan
# ------------------------------------------------------------------------
echo ""
echo "── 4. Static Code Hygiene, Dead-Code & Visual Discipline ──"
python3 - <<'PY'
import pathlib, re

root = pathlib.Path("menubar/Sources")
swift_files = sorted(root.rglob("*.swift"))
all_text = {p: p.read_text(errors="ignore") for p in swift_files}
corpus = "\n".join(all_text.values())

# 4a. Bare SwiftUI colors in Views
bare_hits = []
bare_re = re.compile(r'(?<![A-Za-z0-9_])(\.(?:blue|orange|red)\b|Color\.cyan\b|Color\.white\.opacity\()')
for p, txt in all_text.items():
    if "/Views/" not in str(p):
        continue
    for i, line in enumerate(txt.splitlines(), 1):
        s = line.strip()
        if s.startswith("//"):
            continue
        if bare_re.search(line):
            bare_hits.append(f"{p}:{i}: {s[:90]}")

print(f"  Bare SwiftUI colors in Views: {len(bare_hits)}")
for h in bare_hits[:5]:
    print(f"    - {h}")

# 4b. Debug print/NSLog outside HeadlessCLI
print_hits = []
for p, txt in all_text.items():
    if p.name == "HeadlessCLI.swift":
        continue
    for i, line in enumerate(txt.splitlines(), 1):
        s = line.strip()
        if s.startswith("//"):
            continue
        if re.search(r'(?<![A-Za-z0-9_.])(print|debugPrint|NSLog)\s*\(', line):
            print_hits.append(f"{p}:{i}: {s[:90]}")
print(f"  Debug print/NSLog outside CLI: {len(print_hits)}")
for h in print_hits[:5]:
    print(f"    - {h}")

# 4c. mach_host_self() calls (should only appear in cached static let initializers)
mh_hits = []
for p, txt in all_text.items():
    for i, line in enumerate(txt.splitlines(), 1):
        if "mach_host_self()" in line and not line.strip().startswith("//"):
            mh_hits.append(f"{p}:{i}: {line.strip()[:90]}")
print(f"  mach_host_self() occurrences: {len(mh_hits)} (expect <=2 cached static lets)")
for h in mh_hits:
    print(f"    - {h}")

# 4d. Heuristic unused private func scan
decl_re = re.compile(r'\bprivate\s+(?:static\s+)?func\s+([A-Za-z_][A-Za-z0-9_]*)\s*[<(]')
dead_candidates = []
for p, txt in all_text.items():
    for m in decl_re.finditer(txt):
        fn = m.group(1)
        # Count occurrences in same file (private is file/type scoped)
        occ = len(re.findall(rf'\b{re.escape(fn)}\b', txt))
        if occ <= 1:
            line_no = txt[:m.start()].count("\n") + 1
            dead_candidates.append(f"{p}:{line_no}: private func {fn}")
print(f"  Unused private func candidates: {len(dead_candidates)}")
for c in dead_candidates[:10]:
    print(f"    - {c}")

# 4e. PII check in public docs
pii_re = re.compile(r'(3399810|mazeoz97|urgood2026|d4199d8e-6c3b|104\.202\.107\.65|192\.168\.5\.9|Peter的)', re.I)
pii_hits = []
for doc in [pathlib.Path("README.md"), pathlib.Path("docs/index.html"), pathlib.Path("CHANGELOG.md")]:
    if doc.exists():
        for i, line in enumerate(doc.read_text(errors="ignore").splitlines(), 1):
            if pii_re.search(line):
                pii_hits.append(f"{doc}:{i}")
print(f"  PII leaks in public docs: {len(pii_hits)}")
for h in pii_hits:
    print(f"    - {h}")
PY

# ------------------------------------------------------------------------
# 5. Release Binary & Live Host Process Audit
# ------------------------------------------------------------------------
echo ""
echo "── 5. Installed Binary & Live Host Audit ──"
if [ -x "$BIN" ]; then
  FOR_TESTING="$(nm -gU "$BIN" 2>/dev/null | grep -c 'ForTesting' || true)"
  if [ "$FOR_TESTING" = "0" ]; then
    mark_pass "Release binary has 0 ForTesting symbols"
  else
    mark_fail "Release binary leaked $FOR_TESTING ForTesting symbols"
  fi
  BIN_SZ="$(du -sh "$BIN" | awk '{print $1}')"
  APP_SZ="$(du -sh "$APP" | awk '{print $1}')"
  SIGN_AUTH="$(codesign -dvv "$APP" 2>&1 | grep '^Authority=' | head -n 1 || echo 'Authority=ad-hoc')"
  echo "  Binary: $BIN_SZ | Bundle: $APP_SZ | $SIGN_AUTH"

  LIVE_PID="$(pgrep -x PulseBar | head -n 1 || true)"
  if [ -n "$LIVE_PID" ]; then
    FP_LINE="$(footprint -p "$LIVE_PID" 2>/dev/null | grep 'phys_footprint:' | head -n 1 | xargs || echo 'unknown')"
    THREADS="$(ps -M -p "$LIVE_PID" 2>/dev/null | tail -n +2 | wc -l | tr -d ' ')"
    FDS="$(lsof -p "$LIVE_PID" 2>/dev/null | tail -n +2 | wc -l | tr -d ' ')"
    CPU_SAMPLES="$(top -l 3 -s 1 -pid "$LIVE_PID" -stats cpu 2>/dev/null | awk '/^[[:space:]]*[0-9]+\.[0-9]+[[:space:]]*$/ {printf "%s ", $1}' | xargs)"
    echo "  Live Host PID $LIVE_PID: $FP_LINE | threads=$THREADS | FDs=$FDS | idle CPU=[$CPU_SAMPLES]%"
    FP_MB="$(echo "$FP_LINE" | sed -nE 's/.*phys_footprint:[[:space:]]*([0-9]+(\.[0-9]+)?)[[:space:]]*MB.*/\1/p')"
    if [ -n "$FP_MB" ]; then
      if awk "BEGIN {exit !($FP_MB <= 16.0)}"; then
        mark_pass "Live Host footprint ${FP_MB} MB (<= 16 MB gate)"
      else
        mark_warn "Live Host footprint ${FP_MB} MB (> 16 MB gate)"
      fi
    fi
  else
    mark_warn "PulseBar is not currently running"
  fi
else
  mark_warn "Installed binary not found at $BIN"
fi

# ------------------------------------------------------------------------
# 6. CLI & Native Messaging Cold Latency Benchmarks
# ------------------------------------------------------------------------
echo ""
echo "── 6. CLI & Native Messaging Cold Benchmarks ──"
if [ -x "$BIN" ]; then
  python3 - "$BIN" <<'PY'
import sys, subprocess, time, struct, json, statistics

BIN = sys.argv[1]

# Native Messaging E2E (15 cold runs)
req = json.dumps({"type": "GET_STATUS", "refresh": False}).encode()
framed = struct.pack("<I", len(req)) + req
nm = []
for _ in range(15):
    t0 = time.perf_counter()
    p = subprocess.run([BIN, "chrome-extension://nnklblicagnmkkmeaoapopfedchnfino/"], input=framed, capture_output=True, timeout=5)
    dt = (time.perf_counter() - t0) * 1000
    assert p.returncode == 0, f"NM rc={p.returncode}"
    rl = struct.unpack("<I", p.stdout[:4])[0]
    obj = json.loads(p.stdout[4:4+rl])
    assert obj.get("ok") is True
    nm.append(dt)
nm.sort()
print(f"  Native Messaging E2E (n=15): P50={statistics.median(nm):6.2f} ms | P95={nm[-1]:6.2f} ms | ok=true")

def bench(args, n):
    arr = []
    for _ in range(n):
        t0 = time.perf_counter()
        p = subprocess.run([BIN] + args, capture_output=True, timeout=15)
        dt = (time.perf_counter() - t0) * 1000
        assert p.returncode == 0, f"{args} failed rc={p.returncode}"
        arr.append(dt)
    arr.sort()
    p50 = statistics.median(arr)
    p95 = arr[max(0, int(len(arr) * 0.95) - 1)]
    print(f"  CLI {' '.join(args):22s} (n={n:2d}): P50={p50:6.2f} ms | P95={p95:6.2f} ms | Max={arr[-1]:6.2f} ms")

bench(["help"], 10)
bench(["chrome-shield", "status"], 10)
bench(["purge", "--dry-run"], 10)
bench(["ports"], 5)
bench(["doctor"], 5)
PY
fi

# ------------------------------------------------------------------------
# 7. Swift -O Hot-Path Micro-Benchmarks (SyncTick P50/P99/P99.9 < 5ms)
# ------------------------------------------------------------------------
if [ "$QUICK" = "0" ]; then
  echo ""
  echo "── 7. Swift -O Hot-Path Tail Latency (SyncTick n=500, DiskLens, ProcessCatalog) ──"
  BENCH_DIR="$(mktemp -d /tmp/pb-check-bench.XXXXXX)"
  cat > "$BENCH_DIR/bench.swift" <<'SWIFT'
import Foundation
import Darwin

@main
struct PBBench {
    static func nowMs() -> Double {
        var ts = timespec()
        clock_gettime(CLOCK_UPTIME_RAW, &ts)
        return Double(ts.tv_sec) * 1000.0 + Double(ts.tv_nsec) / 1_000_000.0
    }

    static func pct(_ sorted: [Double], _ p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let idx = min(sorted.count - 1, max(0, Int(Double(sorted.count - 1) * p)))
        return sorted[idx]
    }

    static func report(_ name: String, _ samples: [Double], gateP999: Double) -> Bool {
        let s = samples.sorted()
        let p50 = pct(s, 0.50)
        let p99 = pct(s, 0.99)
        let p999 = pct(s, 0.999)
        let mx = s.last ?? 0
        let over5 = s.filter { $0 > 5.0 }.count
        let ok = p999 < gateP999
        let status = ok ? "PASS" : "FAIL"
        print(String(format: "  [%@] %-30@ n=%-3d | P50=%6.3f ms | P99=%6.3f ms | P99.9=%6.3f ms | Max=%6.3f ms | >5ms=%d",
                     status, name as NSString, s.count, p50, p99, p999, mx, over5))
        return ok
    }

    static func main() {
        let mach = MachMetricsService()
        // Warmup
        for _ in 0..<20 {
            _ = mach.sampleCPUPercent()
            _ = mach.sampleMemory()
            _ = mach.sampleNetSpeedKBps()
            _ = mach.sampleLoad1()
            _ = mach.sampleIdleSeconds()
        }

        // 1. SyncTick x 500
        var syncSamples: [Double] = []
        syncSamples.reserveCapacity(500)
        for _ in 0..<500 {
            let t0 = nowMs()
            _ = mach.sampleCPUPercent()
            _ = mach.sampleMemory()
            _ = mach.sampleNetSpeedKBps()
            _ = mach.sampleLoad1()
            _ = mach.sampleIdleSeconds()
            syncSamples.append(nowMs() - t0)
        }
        let ok1 = report("SyncTick (CPU+Mem+Net+Load)", syncSamples, gateP999: 5.0)

        // 2. ProcessCatalog.describe x 6 x 500
        let names = ["WindowServer", "sysmond", "bluetoothd", "airportd", "swift-frontend", "PulseBar"]
        var catSamples: [Double] = []
        catSamples.reserveCapacity(500)
        for _ in 0..<500 {
            let t0 = nowMs()
            for n in names {
                _ = ProcessCatalog.describe(name: n, isSystemSample: false, isProtected: false, hasAppIcon: false)
            }
            catSamples.append(nowMs() - t0)
        }
        let ok2 = report("ProcessCatalog.describe x6", catSamples, gateP999: 0.5)

        // 3. DiskLens quickList /Applications x 200
        var diskSamples: [Double] = []
        diskSamples.reserveCapacity(200)
        for _ in 0..<200 {
            let t0 = nowMs()
            _ = PulseBarDiskAnalyzer.quickListDirectory("/Applications")
            diskSamples.append(nowMs() - t0)
        }
        let ok3 = report("DiskLens quickList /Apps", diskSamples, gateP999: 2.0)

        if !(ok1 && ok2 && ok3) { exit(2) }
    }
}
SWIFT

  if swiftc -O -whole-module-optimization -parse-as-library \
      -lsqlite3 -framework IOKit -framework CoreAudio \
      menubar/Sources/Models/PolicyConstants.swift \
      menubar/Sources/Models/TelemetryModels.swift \
      menubar/Sources/Theme/Localization.swift \
      menubar/Sources/Theme/DesignSystem.swift \
      menubar/Sources/Models/AlertPolicy.swift \
      menubar/Sources/Models/ProcessCatalog.swift \
      menubar/Sources/Services/SelfCheckService.swift \
      menubar/Sources/Services/SystemMaintenanceService.swift \
      menubar/Sources/Services/DiskAnalyzerService.swift \
      menubar/Sources/Services/AppUninstallerService.swift \
      menubar/Sources/Services/EgressGeoService.swift \
      menubar/Sources/Services/ChromeShieldService.swift \
      menubar/Sources/Services/MachMetricsService.swift \
      menubar/Sources/Services/SystemProcessSampler.swift \
      menubar/Sources/Services/PrivacyMonitorService.swift \
      menubar/Sources/Services/AITokenLedgerService.swift \
      menubar/Sources/Services/AITokenLedgerService+Scanner.swift \
      menubar/Sources/Services/AITokenLedgerService+Reports.swift \
      menubar/Sources/Services/AIProjectAttributionService.swift \
      "$BENCH_DIR/bench.swift" \
      -o "$BENCH_DIR/pb-bench" 2>"$BENCH_DIR/build.err"; then
    if "$BENCH_DIR/pb-bench"; then
      mark_pass "All Swift -O hot-path tail latency gates (<5ms P99.9) passed"
    else
      mark_fail "One or more Swift -O hot-path latency gates exceeded threshold"
    fi
  else
    mark_warn "Micro-benchmark compile failed:"
    cat "$BENCH_DIR/build.err" | tail -n 10
  fi
  rm -rf "$BENCH_DIR"
fi

echo ""
echo "========================================================================"
printf "  Summary: %d PASS | %d WARN | %d FAIL\n" "$PASS_COUNT" "$WARN_COUNT" "$FAIL_COUNT"
echo "========================================================================"
if [ "$FAIL_COUNT" -gt 0 ]; then
  exit 1
fi
