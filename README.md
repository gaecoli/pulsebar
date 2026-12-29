# PulseBar

Free & open-source (`MIT`) **100% Pure-Swift Single-Process** macOS Apple Silicon menu bar monitor, AI token ledger, and hardware Soft-KVM (`2.8 MB` total app bundle, `1.4 MB` binary, **1 single process**, `18 MB` idle RAM, `0.0%` idle CPU, `7 KB` `PBL3` binary ledger).

## Architecture & Highlights

- **Single Native Binary (Zero Background Daemons)**: One stripped `1.4 MB` `arm64` Swift 5.9 `@Observable` executable powers both the Liquid Glass menu bar UI and the zero-AppKit headless CLI (`pulsebar status | doctor | report | once`).
- **Custom `PBL3` Binary Storage (`ledger.pbl`)**: String-pool interning + `~/` path compaction + LEB128 varints + Apple Silicon hardware `COMPRESSION_LZ4` — shrinks a `261 KB` JSON ledger down to **`~7 KB`** (a single APFS filesystem block) with `< 0.02 ms` load time.
- **100% Zero-Subprocess Kernel Telemetry**: Direct Mach, Darwin C, IOKit & SQLite3 C APIs (`host_processor_info`, `host_statistics64`, `getifaddrs`, `proc_listallpids`, `proc_pid_rusage`, `IOPowerSources`, `IOPMAssertion`, `sqlite3_open_v2`) — exact Activity Monitor & Finder accuracy with zero `ps`/`netstat` forks.
- **Real-Time `kqueue` AI Token & Cost Ledger**: Event-driven incremental byte-offset parser for Antigravity, Claude Code, Codex, Copilot, DeepSeek, Muse, and OpenCode with crash-safe `0600` ledger persistence.
- **Zero-Invasion Environment Isolation**: Launches desktop AI apps, terminals (`cmux` / `iTerm` / `Ghostty` / `Warp` / `Terminal`), and isolated Chrome (`PulseBar AI Shield` MV3) aligned to your proxy egress timezone via `open --env`.
- **Display DDC/CI, Audio & Multi-Mac Soft-KVM**: External monitor hardware brightness, dynamic VCP `0x60` input switching, dead-pixel tester, Bluetooth peripheral batteries, anti-HFP microphone lock, and optional encrypted Bonjour LAN Soft-KVM.

## Install

```bash
curl -fsSL https://raw.githubusercontent.com/gaecoli/pulsebar/main/scripts/install.sh | bash
```

Or via Homebrew:

```bash
brew tap gaecoli/tap
brew install --cask --no-quarantine gaecoli/tap/pulsebar
```

## CLI

```bash
pulsebar status    # Live host, AI tokens, quotas & egress TZ (~5ms, zero AppKit)
pulsebar doctor    # Read-only health, ledger & privacy diagnostics
pulsebar report    # 7-day Markdown usage summary
```

## License

[MIT](LICENSE) — 100% free & open-source, 100% local, zero telemetry uploads.
