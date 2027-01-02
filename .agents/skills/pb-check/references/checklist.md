# PulseBar Deep Audit Checklist

Reference criteria for `/pb-check` deep reviews. Only flag issues backed by exact file/line evidence or measured output.

## 1. Performance, Spikes (瞬跳) & Tail Latency (`< 5 ms`)
- **Main-thread purity**: No `FileManager` directory walks, `Process`/`posix_spawn`, `lsof`, `sqlite3`, or `JSONDecoder` over large files inside SwiftUI `body` or main-actor sync ticks.
- **Sync telemetry tick**: CPU, Memory, 64-bit Network delta, Load, Idle must execute in `< 1 ms` typical and `< 5 ms` P99.9. Process sampling (`processQueue`), SoC temperature (`temperatureQueue`), and Finder disk capacity (`FinderDiskCache`) must remain off-tick and single-flight.
- **Anti-spike smoothing**: Check `MetricSmoother` weights/thresholds and `NetworkRateState` 64-bit/32-bit wrap & interface-switch guards.
- **Chart scrolling smoothness**:
  - No `@State` hover mutations on high-level container views (isolate hover states into leaf views like `SidebarNavRow`, `HeaderControlButton`).
  - Avoid unnecessary `.drawingGroup()` / offscreen shadows / double `.ultraThinMaterial` layers inside `ScrollView`.
  - Use `autoreleasepool` inside tight filesystem / SQLite / JSONL scan loops.
- **Idle Host hygiene**: `phys_footprint ≤ 16 MB`, `mach_host_self()` cached via `static let` (never leaked per tick), UI worker exits cleanly after panel hide + `malloc_zone_pressure_relief`.

## 2. Dead Code & Code Hygiene
- **Unused declarations**: Scan for unused `private func`, `private static`, unused `enum`/`struct`, dead `@State`/`var` fields, and commented-out code blocks.
- **Debug leftovers**: No stray `print(`, `debugPrint(`, or `NSLog(` in `menubar/Sources/Views/` or `Services/` (excluding `HeadlessCLI.swift`).
- **Build & test parity**: Every pure-Swift service compiled in `build.sh` that holds business logic should be included in `Makefile`'s `test` target and covered by tests.
- **Release binary cleanliness**: `nm -gU` must report `0` `ForTesting` / test-hook symbols.

## 3. Functional Correctness & Security Boundaries
- **Subprocess safety**: Direct-argv `Process`/`posix_spawn` only; zero `/bin/sh` / `/bin/bash` in background polling/scanning; no `rm -rf` in cleanup/uninstall paths.
- **Symlink & TOCTOU defense**: File reads/writes in private caches, Native Messaging manifests, and Disk Lens use `O_NOFOLLOW` / `AT_SYMLINK_NOFOLLOW` / `lstat` checks and atomic temp+rename.
- **Destructive confirmations**: Every destructive UI action (Stop process/port, Trash large file, Purge build artifacts, Clean installers, App uninstall, Startup disable, Screen wipe, Optimize, Self-upgrade, Quit menu bar app) requires a default-Cancel confirmation.
- **Chrome Privacy Shield (MV3)**:
  - Zero `http://127.0.0.1:9199` references or open TCP ports.
  - Zero `host_permissions` needed; uses `nativeMessaging` + deterministic `key`.
  - `rules_local_shield.json` blocks third-party probes to `localhost`, `127.0.0.1`, `[::1]`, `0.0.0.0`, `*.local`, `10/8`, `172.16/12`, `192.168/16`, `169.254/16` while keeping `excludedInitiatorDomains` for local dev and `domainType: "thirdParty"` for first-party router/NAS pages.
  - `bridge.js` writes zero `data-pb-*` attributes onto `<html>`.
- **Port Exposure Audit**: `ListeningPort.classifyAddress` cleanly separates `loopback` (`127.*`, `::1`, `localhost`) from `lanExposed` (`*`, `0.0.0.0`, `::`, LAN IPs) and sorts exposed ports first.

## 4. Nordic Slate UI/UX & Visual Consistency
- **Adaptive colors**: Zero bare `.blue`, `.orange`, `.red`, `Color.cyan`, or light-mode-invisible `Color.white.opacity(...)` borders in `Views/`; use `DS.Palette.*`.
- **Typography & layout**: `10pt` card spacing, `12pt` card padding, `26×26` `CardIconBadge`, minimum font size `≥ 9.5pt`, `.monospacedDigit()` on live percentages/counts/bytes/costs.
- **AI Quotas**: Calm neutral card surfaces (no alarming red/pink tinted boxes); official brand icons only in Quota card headers, Signed-in pills, and prepaid balance chip (NOT in Model Ranking or Project tags).
- **Overview & Devices**: Battery/Power ring uses Nordic emerald (`DS.Palette.success`); Bluetooth uses proportional `MiniBatteryGlyph`; Top Processes header has no unrelated AI agent pills.
- **Disk Lens & Uninstaller**: Strip `.app` suffix from app display names; no developer `xxms` timing strings in user UI; show real app icons for `.app` bundles.
- **QuickMenu**: Anchored strictly under status bar icon (`setFrame` applied after attaching `contentViewController`) with zero downward drift.

## 5. Privacy, Redaction & Release Alignment
- **No PII in public repo**: Check `README.md`, `docs/`, `CHANGELOG.md`, and `git diff` for personal emails, hostnames (e.g. `Peter`), LAN/WAN IPs, or personal UUIDs.
- **Version parity**: `VERSION`, `/Applications/PulseBar.app/Contents/Info.plist`, `Casks/pulsebar.rb`, `CHANGELOG.md` top heading, `README.md`, `docs/index.html`, and `ChromeShieldService.swift` fallback version must stay aligned before releasing.
- **Artifact integrity**: If `dist/` exists, verify `Casks/pulsebar.rb` `sha256` equals `shasum -a 256 dist/PulseBar-v<VERSION>-universal.zip`.
