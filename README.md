# PulseBar

**One native Swift process. `2.9 MB` app. `13.7 MB` idle footprint. `0.0%` CPU. `0` idle wakes.**

Free & open-source (`MIT`) Apple Silicon macOS menu bar monitor, AI token ledger, privacy guard, and LAN Soft-KVM — zero Electron, zero Go daemon, zero root helper, zero telemetry uploads.

## Highlights

- **Single Native Binary (Zero Daemons)**: One stripped `arm64` Swift 5.9 `@Observable` executable powers both the pure-AppKit-entry menu bar UI and the zero-AppKit headless CLI (`pulsebar status | doctor | report | once`).
- **Custom `PBL3` Binary Ledger (`ledger.pbl`)**: String-pool interning + `~/` path folding + LEB128 varints + Apple Silicon hardware `COMPRESSION_LZ4` — shrinks a `261 KB` JSON ledger down to **`~7 KB`** with `< 0.02 ms` load time.
- **Zero-Subprocess Kernel Telemetry**: Direct Mach, Darwin C, IOKit & SQLite3 APIs (`host_processor_info`, `host_statistics64`, `getifaddrs`, `proc_listallpids`, `proc_pid_rusage`, `IOHIDEventSystem`, `AppleSmartBattery`, `IOPMAssertion`, `sqlite3_open_v2`) — real **SoC temperature (`°C`)** and **live battery charge/discharge power (`W`)** with zero `ps`/`netstat` forks.
- **Zero-Polling Privacy & Safety Controls**: Event-driven camera/microphone indicator (`CoreAudio` + lazy `CoreMediaIO`), hover **quick-stop** for runaway processes (with system/network process protection lock), and **clean-screen keyboard/trackpad lock** (hold `ESC` 1.5s to exit).
- **Real-Time `kqueue` AI Token & Cost Ledger**: Incremental byte-offset tracking for Antigravity, Claude Code, Codex, Copilot, DeepSeek, Muse, and OpenCode with crash-safe `0600` persistence and edge quota/battery alerts.
- **Display DDC/CI, Audio, Egress TZ & Soft-KVM**: External monitor brightness & dynamic VCP `0x60` input switching, dead-pixel tester, Bluetooth peripheral batteries, anti-HFP mic lock, proxy-aligned isolated launch (`open --env` + `PulseBar AI Shield`), and optional encrypted Bonjour LAN Soft-KVM.

## Install

```bash
curl -fsSL https://raw.githubusercontent.com/gaecoli/pulsebar/main/scripts/install.sh | bash
```

Or via Homebrew:

```bash
brew tap gaecoli/tap
brew install --cask gaecoli/tap/pulsebar
# Upgrade later:
brew update && brew upgrade --cask gaecoli/tap/pulsebar
# If macOS Gatekeeper blocks first launch (ad-hoc signed):
xattr -dr com.apple.quarantine /Applications/PulseBar.app
```

## CLI

```bash
pulsebar status    # Live host, SoC °C, battery W, AI tokens & egress TZ (~5ms, zero AppKit)
pulsebar doctor    # Read-only health, ledger & privacy diagnostics
pulsebar report    # 7-day Markdown usage summary
pulsebar once      # JSON summary snapshot
```

## License

[MIT](LICENSE) — 100% free, open-source, and local-only.
