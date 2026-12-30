# Changelog

All notable changes to PulseBar are documented here.

## [v2.2.11] - 2026-12-31

### Performance & Security
- **`pulsebar doctor` 459× faster (`3171.8 ms` → `8.9 ms`)**: Read provider counts directly from in-memory ledger buckets (zero accidental network requests).
- **Multi-core App Uninstaller (`115.4 ms` → `87.8 ms`)**: Parallelized app + leftover scanning with `DispatchQueue.concurrentPerform` and hoisted `LaunchAgents` listing (strict `deinitialize`, `0 leaks`).
- **Overall in-process latency**: **`~18.7 ms`** average (`purge` `6.2 ms`, `ai --md` `6.4 ms`, `analyze /tmp` `6.5 ms`, `ai --csv` `6.5 ms`, `startup` `8.7 ms`, `doctor` `8.9 ms`).
- **Zero shell execution**: Rewrote self-upgrade as pure Swift + `CryptoKit.SHA256` verification + explicit argument arrays (0 `/bin/bash` / `/bin/sh` calls repo-wide).
- **Retina HD sharpness & lower GPU load**: Removed double-blur `.ultraThinMaterial` from cards and offscreen shadows from uninstall icons / AI trend path; crisp `0.5pt` borders; `0.5pt` pixel-snapped menu bar text.

### Added
- **Interactive Disk Space Lens Bar**: DaisyDisk-style color-coded segmented storage bar + clickable legend chips linked to directory rows below.
- **Equalized Timezone Guard Layout**: Exact 50/50 width & `30pt` height alignment.
- **Dual Release Artifacts**: Publishes both lean **`arm64`** (`~3.7 MB`) for M1–M4 Macs and **`universal`** (`arm64 + x86_64`) for Intel Macs.

### Tests
- Expanded pure-Swift unit test suite to **32 passed, 0 failed**.

## [v2.2.10] - 2026-12-31

### Added
- **Universal Binary (`arm64 + x86_64`)**: Release artifacts now support both Apple Silicon and Intel Macs.
- **Remember Last Position**: Persists the last selected tab and Disk Lens directory across restarts (validated on launch).
- **AI Cost Trend & Markdown Copy**: Toggle between `Token` and `$` on 7d/30d trend charts, plus one-click copy Markdown button.
- **Menu Bar AI `$` & Custom Global Hotkey**: Toggle today's AI spend in the menu bar (`AI$`) and switch global hotkey between `⌘⇧M`, `⌥Space`, `⌃⌥M`, or `Off` (via Carbon, zero Accessibility permission needed).
- **Top 20 Large Files Scanner**: On-demand pure-POSIX scanner (`≥50 MB`, `AT_SYMLINK_NOFOLLOW`, TCC-safe, 450ms hard deadline) with Finder reveal & move-to-Trash.
- **Listening TCP Ports Inspector**: On-demand `lsof -nP -iTCP -sTCP:LISTEN` viewer with safe `SIGTERM` termination (`pid > 1 && pid != getpid()`).
- **Dry-Run Preview**: Copy safe cache cleanup item list before deleting.

## [v2.2.9] - 2026-12-31

### Added
- **Bilingual UI (EN / 简体中文)**: Inline zero-resource localization (`Localization.swift`) with instant switcher (`Auto / 中 / EN`) in the right-click menu and `PULSEBAR_LANG` environment override.
- **Menu Bar Customization**: Added Battery (`BAT`) indicator, quick presets (`Min / Dev / Bat`), and Appearance toggle (`Auto / Light / Dark`).
- **Threshold & AI Budget Alerts**: Configurable CPU / Memory / Disk free GB threshold sliders, low-battery alert, and AI daily budget alert with 6-hour cooldown (`AlertPolicy.swift`).
- **Expanded AI Ecosystem**: Added local scanning for **Cursor** and **Gemini CLI**, updated model pricing (`gpt-5`, `o3`, `gpt-4o`, `gpt-4.1`, `o4-mini`, `gemini-2.5-flash`, `deepseek-r1`), CSV export button in UI, and headless CLI `pulsebar ai [--csv|--md]`.
- **Disk Space Lens Context Menu**: Right-click any entry to Copy Path, Open in Terminal (via `NSWorkspace`, zero shell injection), Reveal in Finder, or Move to Trash.
- **CI, Tests & Distribution**: Pure-Swift unit test suite (`make test`, 20 tests), `.github/workflows/ci.yml`, `.github/workflows/release.yml` with `PULSEBAR_UNIVERSAL=1` support, bilingual `README.md`, and static landing page `docs/index.html`.

### Fixed
- Eliminated the last Swift `Sendable` capture warning — release builds now complete with **0 warnings**.

## [v2.2.8] - 2026-12-30
- Pixel-aligned progress bars, size labels, and action slots in Disk Space Lens.

## [v2.2.7] - 2026-12-30
- Rewrote Disk Space Lens using pure POSIX `opendir`/`readdir`/`fstatat` streaming scan with LRU cache and breadcrumbs (`~58 ms` on `~/Library`).
- Deepened AI quota bar and model breakdown contrast.

## [v2.2.6] - 2026-12-30
- Refined SF Pro typographic hierarchy with monospaced digits.
- Normalized AI quota window labels (`5h` / `7d`).
- Added bar + line trend chart, battery health/cycle readout, uptime, and display physical port detection.
