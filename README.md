# PulseBar

Free & open-source (`MIT`) macOS Apple Silicon menu bar monitor, AI token ledger, and hardware Soft-KVM — built with native Swift 5.9 `@Observable`, zero-subprocess Darwin/IOKit kernel telemetry, and Unix Domain Socket IPC (`~24 MB` total RAM, `0.0%` idle CPU, `0` periodic disk writes).

## Highlights

- **Zero-Subprocess Host Telemetry**: Direct Mach & Darwin C syscalls (`host_processor_info`, `host_statistics64`, `getifaddrs`, `proc_listallpids`, `proc_pid_rusage`, `IOPowerSources`, `IOPMAssertion`) — matches macOS Activity Monitor & Finder with zero `ps`/`netstat` forks.
- **Real-Time AI Token & Cost Ledger**: `kqueue`-driven incremental parser for Antigravity, Claude Code, Codex, Copilot, DeepSeek, Muse, and OpenCode over a `0600` Unix Domain Socket (`~/.cache/pulsebar/pulsebar.sock`).
- **Zero-Invasion Environment Isolation**: Launches desktop AI apps, terminals (`cmux` / `iTerm` / `Ghostty` / `Warp` / `Terminal`), and isolated Chrome (`PulseBar AI Shield` MV3) aligned to your proxy egress timezone via `open --env` without modifying system settings.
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
pulsebar status    # Live host, AI tokens & quotas
pulsebar doctor    # Read-only health, socket & privacy diagnostics
pulsebar report    # 7-day Markdown usage summary
```

## License

[MIT](LICENSE) — 100% free & open-source, 100% local, zero telemetry uploads.
