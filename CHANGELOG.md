# Changelog

All notable changes to PulseBar are documented here.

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
