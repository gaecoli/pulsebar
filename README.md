# PulseBar

**Local-First AI & Host Telemetry Agent for macOS Apple Silicon** — native SwiftUI Liquid Glass menu bar & Dock app powered by an ultra-lightweight pure-Go daemon (`CGO_ENABLED=0`, ~9 MB RAM, 0.0% idle CPU, 0 Idle Wake Ups).

## Features

- **Real-Time AI Token & Cost Ledger**: Zero-dependency incremental log parser with `kqueue` event-driven wakeups for Antigravity, Claude Code, Codex, Copilot, DeepSeek, Muse, and OpenCode. Tracks exact Input / Output / Cache Read tokens, Prompt Cache savings, and per-model breakdowns.
- **Native macOS Liquid Glass UI**: Translucent frosted-glass dashboard accessible from the Dock, top menu bar, or global hotkey `⌘⇧M` (`Esc` to dismiss and release GPU/SwiftUI caches immediately).
- **Host & Network Telemetry**: Compact ring gauges (CPU, Memory, Disk, Battery), interactive hover network speed chart, single-row active AI agents, Top 3 processes, and optional Surge 24h node health heatmap + one-click exit switching.
- **Zero-Invasion AI Isolation**:
  - **Desktop AI App Launcher**: Launches/relaunches Orca, Cindy, Claude, ChatGPT, Antigravity, Cursor, or local terminals (`cmux` / `iTerm` / `Terminal`) with `TZ` & `LC_ALL` aligned to your active proxy exit via native `open --env` — never touches `~/.zshrc` or macOS system clock.
  - **Bundled Chrome MV3 Extension (`PulseBar AI Shield`)**: Located inside `PulseBar.app/Contents/Resources/chrome-ext` — aligns TimeZone, `Accept-Language`, and `navigator.languages` only on foreign AI sites + blocks WebRTC IP leaks (`disable_non_proxied_udp`).
- **Built-in CLI (`pulsebar`)**:
  - `pulsebar status` — live host, AI usage, quotas, and network snapshot
  - `pulsebar doctor` — 16-point integrity, permission, IPv6, and proxy anti-leak self-check
  - `pulsebar report` — 7-day Markdown usage summary
- **Privacy First**: 100% local, zero telemetry uploads, strict `127.0.0.1` read-only HTTP API, outbound sensitive-data redaction, `0600` state files with `fsync` + `.bak` crash recovery.

## Install

### Option 1: One-Line Installer (Zero Gatekeeper Popup, Recommended)

```bash
curl -fsSL https://raw.githubusercontent.com/gaecoli/pulsebar/main/scripts/install.sh | bash
```

### Option 2: Homebrew

```bash
brew tap gaecoli/tap
brew trust gaecoli/tap
brew install --cask --no-quarantine gaecoli/tap/pulsebar
```

To upgrade later (or use the built-in one-click Upgrade banner inside PulseBar):

```bash
brew upgrade --cask pulsebar
```

### Option 3: Direct Download (`.dmg`)

1. Download `PulseBar-v1.0.0-arm64.dmg` from [GitHub Releases](https://github.com/gaecoli/pulsebar/releases).
2. Drag **PulseBar.app** into `/Applications` and launch it.
3. If macOS Gatekeeper warns on first open (unsigned open-source build), run once:
   ```bash
   xattr -dr com.apple.quarantine /Applications/PulseBar.app
   ```

## Build from Source

```bash
./scripts/release.sh 1.0.0
```
