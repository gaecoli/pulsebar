---
name: pb-check
description: >-
  Comprehensive PulseBar quality, performance, dead-code, UX/design, privacy, and release-readiness audit.
  Use when the user invokes /pb-check or /pulsebar-check, or asks to audit PulseBar performance
  (P99/P99.9 < 5ms, spikes/瞬跳, idle memory/CPU), scan for dead code or redundant renders,
  check UI/UX polish, verify Chrome Privacy Shield & port exposure, or do a pre-release sweep.
---

# PulseBar Ultimate Check (`/pb-check`)

Run an exhaustive, evidence-backed engineering, performance, code-hygiene, privacy, and UX audit of `/Users/guyu/orca/projects/pulsebar` without mutating user data, real ledgers, or `~/Library/Preferences`.

## Modes

- **Default (`/pb-check`)**: Full automated benchmark & static/functional audit (`scripts/pb-check.sh`) + targeted code/UX review of recent changes (`git diff` or full scan if clean).
- **Deep (`/pb-check deep`)**: Full codebase dead-code sweep, SwiftUI render/spike review, and live UI spot-check via `orca computer` (read `orca-computer-use` skill first if driving UI).
- **Pre-release (`/pb-check release`)**: Adds version alignment, Cask SHA-256 parity, screenshot PII redaction check, and clean git tree verification.

## Execution Workflow

1. **Run the automated verification & benchmark script first**:
   ```bash
   bash /Users/guyu/orca/projects/pulsebar/.agents/skills/pb-check/scripts/pb-check.sh
   ```
   Pass `--quick` only if the user explicitly asks to skip the 500-iteration Swift `-O` micro-benchmark.

2. **Inspect every non-PASS gate & perform targeted static review**:
   - Read [references/checklist.md](./references/checklist.md) for the full 6-pillar inspection criteria (Performance & Anti-Spike, Dead Code & Static Hygiene, Functional & Boundary Safety, Nordic Slate UI/UX, Privacy & Redaction, Release Alignment).
   - Check recent diffs (`git status`, `git diff`, or `git show --stat HEAD`) for:
     - **Render & spike traps**: unthrottled `onHover` mutating parent `@Observable` state, sync I/O / `Process` / `lsof` inside SwiftUI `body` or main thread, missing `MetricSmoother` / 64-bit counter wrap protection, missing `autoreleasepool` in file-scan loops.
     - **Dead code & bloat**: unused `private func` / helper types, unreachable branches, leftover `print(`/`NSLog`, unused `@State` vars, orphaned resources.
     - **Resource leaks**: raw `mach_host_self()` per-tick calls (must be cached `static let`), unclosed file descriptors, timers not invalidated on panel hide.
     - **UX & visual discipline**: bare SwiftUI colors (`.blue`, `.orange`, `.red`, `Color.cyan`, `Color.white.opacity`), font sizes `< 9.5pt`, missing `.monospacedDigit()`, `.app` suffixes leaking into Disk Lens/Uninstaller, dev `xxms` strings in user UI, AI brand icons appearing outside quota headers/signed-in pills, or alarm red/pink quota card backgrounds.

3. **Verify zero side effects**:
   - Confirm `~/Library/Preferences` plist count is unchanged before and after tests.
   - Never touch real `~/.cache/pulsebar/ledger.pbl` or modify user `UserDefaults` without explicit backup & restore.

## Hard Thresholds (Scorecard Gates)

| Metric | PASS Gate |
|---|---|
| `SyncTick` (CPU+Mem+Net+Load+Idle, `-O`, n=500) | **P99 < 2.0 ms**, **P99.9 < 5.0 ms**, **0 spikes > 5 ms** |
| `DiskLens.quickList /Applications` (`-O`, n=200) | **P99 < 1.0 ms** |
| `ProcessCatalog.describe ×6` (`-O`, n=500) | **P99 < 0.1 ms** |
| Live Host `phys_footprint` / idle CPU | **`≤ 16 MB`** / **`< 1.0%`** (1 core) |
| Native Messaging cold E2E (`n=15`) | **P50 < 10 ms**, **P99 < 20 ms**, `ok: true` |
| CLI `purge --dry-run` / `chrome-shield status` | **P50 < 10 ms** |
| Unit & incremental tests (`make test`) | **0 failed**, **0 Preferences pollution** |
| Release binary `ForTesting` symbols | **0** |
| `chrome-ext` JSON/JS/no-`9199`/no-`data-pb-*` | **100% clean** |

## Output Format

Report concisely in Chinese (unless user wrote English):
1. **总体结论**（PASS / WARN / FAIL + 一句话评价）
2. **性能实测 Scorecard**（表格列出 P50 / P99 / P99.9 / Max、常驻内存、空闲 CPU、CLI 延迟及达标状态）
3. **分优先级问题清单**（`P0` 阻断 / `P1` 重要 / `P2` 优化，每条必须带 `file://` 精确文件行号与复现证据）
4. **未覆盖项说明**（如锁屏未测 UI、未做真实管理员弹窗点击等，明确区分实测事实与未验证项）
5. 若存在可安全自动修复的问题，给出明确建议并询问是否直接修复并安装本地验证（或按用户要求直接动手）。
