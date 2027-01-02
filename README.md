<div align="center">

# PulseBar

**See what your AI coding tools cost — and keep your Mac fast — right in the menu bar.**

Pure Swift · single binary · zero background daemons · **`0` telemetry** · **14 MB** idle · Apple Silicon & Intel · EN / 简体中文

```bash
brew install --cask gaecoli/tap/pulsebar
```

[Install](#install) · [Features](#features) · [Chrome Shield](#chrome-privacy-shield-mv3) · [CLI](#cli) · [Performance](#performance) · [Docs](https://gaecoli.github.io/pulsebar/) · [中文说明](#中文说明)

<br />

<img src="docs/assets/ai-quotas.png" alt="PulseBar AI token usage, spend, and official provider quota bars" width="760" />

</div>

---

## Why PulseBar?

- **Local-first AI usage & quotas** — tracks tokens, spend, cache savings, project attribution, and reset countdowns across **14 AI coding tools** (Claude, Codex, Antigravity, Copilot, Cursor, Gemini CLI, DeepSeek, Windsurf, Cline, OpenCode, Kiro, Muse, Aider, Zed) with **44 built-in official AI brand icons**.
- **Built for zero anxiety & zero bloat** — pure AppKit host (~**14 MB** `phys_footprint`, **0.39%** idle CPU, **0.50 ms** P99 sync tick); the SwiftUI panel spawns on demand and exits cleanly 15s after closing.
- **Full macOS cockpit** — live system telemetry, plain-language Process Explainer, POSIX Disk Space Lens (Treemap + Bar chart), Smart App Uninstaller, LaunchAgents & listening TCP ports, plus external display DDC/CI, audio & Bluetooth battery controls.

---

## Screenshots

<table>
  <tr>
    <td align="center"><b>Overview (Light)</b><br /><img src="docs/assets/overview-light.png" width="400" alt="PulseBar Overview Light" /></td>
    <td align="center"><b>Overview (Dark · English)</b><br /><img src="docs/assets/overview-dark.png" width="400" alt="PulseBar Overview Dark" /></td>
  </tr>
  <tr>
    <td align="center"><b>AI Usage &amp; Official Provider Quotas</b><br /><img src="docs/assets/ai-quotas.png" width="400" alt="PulseBar AI Usage & Quotas" /></td>
    <td align="center"><b>POSIX Disk Space Lens (Treemap)</b><br /><img src="docs/assets/disk-lens.png" width="400" alt="PulseBar Disk Space Lens" /></td>
  </tr>
  <tr>
    <td align="center"><b>Installed Apps &amp; Smart Uninstaller</b><br /><img src="docs/assets/uninstall.png" width="400" alt="PulseBar Smart Uninstaller" /></td>
    <td align="center"><b>System Doctor &amp; Listening Ports</b><br /><img src="docs/assets/health-ports.png" width="400" alt="PulseBar System Doctor & Ports" /></td>
  </tr>
  <tr>
    <td align="center"><b>Devices · DDC/CI · Mini Battery</b><br /><img src="docs/assets/devices.png" width="400" alt="PulseBar Devices Control" /></td>
    <td align="center"><b>Right-Click Quick Settings</b><br /><img src="docs/assets/quick-menu.png" width="220" alt="PulseBar Quick Menu" /></td>
  </tr>
</table>

---

## Features at a Glance

| Module | What it does |
|---|---|
| **Overview** | Real-time CPU (click for P/E cores & GPU), memory (`Active / Wired / Compressed / Swap`), disk, network (`LAN` / `WAN` IP + speed), SoC temp, battery, and Top 6 processes with one-click plain-language explanations. |
| **AI Usage & Quotas** | Local incremental binary ledger (`0600`), 7d/30d Token & `$` trend charts, per-model & per-project attribution, calm Linear/Apple quota bars with 44 official icons, reset countdowns, DeepSeek balance, and CSV/Markdown export. |
| **Disk Lens & Cleaner** | Pure POSIX (`AT_SYMLINK_NOFOLLOW`) directory scanner with interactive Treemap & Bar chart, Top 20 large files, 3-stage SHA-256 duplicate finder, safe cache cleaner (dry-run preview), and project build artifact purge. |
| **Smart Uninstaller** | Multi-core parallel scan of apps and associated user data; reversible Trash removal with native macOS SecurityAgent admin authorization for root-owned `/Applications/*.app` bundles (no `rm -rf`). |
| **Startup, Ports & Doctor** | Reversible `LaunchAgents` toggles, on-demand **Listening Ports & LAN Exposure Audit** (flags `0.0.0.0` / `*` LAN-exposed services vs `127.0.0.1` loopback, confirmed `SIGTERM`), Chrome Privacy Shield status, and a 9-point local system doctor running in **`~6.8 ms`**. |
| **Chrome Privacy Shield** | Bundled MV3 extension (`chrome-ext/`) that blocks external websites from scanning `localhost` / `127.0.0.1` / `[::1]` / RFC1918 LAN ports, prevents WebRTC local IP leaks, and syncs via **zero-open-port Chrome Native Messaging** (no localhost HTTP port, zero `<html>` DOM attributes). |
| **Devices & Finder** | External monitor DDC/CI brightness & input switching, dead-pixel test, screen-wipe keyboard lock, CoreAudio switcher & mic lock, Bluetooth mini-battery gauges, and notch-aware Menu Bar Icon Finder (`⌘K`). |

> **Privacy & Safety**: Zero telemetry, zero cloud reporting, direct-argv `posix_spawn`/`Process` for all background monitoring & scanning, `CryptoKit.SHA256`-verified self-upgrade, and default-Cancel confirmations before destructive actions. User-triggered OS exceptions: isolated Terminal `.command`, desktop notifications, and native SecurityAgent admin authorization when trashing root-owned `/Applications/*.app`.

---

## Chrome Privacy Shield (MV3)

PulseBar bundles a lightweight **Manifest V3** Chrome extension (`PulseBar.app/Contents/Resources/chrome-ext`) focused on local privacy and blocking external port scans:

- **Anti-Localhost & LAN Port Scan**: `declarativeNetRequest` blocks external third-party web pages from probing `localhost`, `127.0.0.1`, `[::1]`, `0.0.0.0`, `*.local`, and RFC1918/link-local LAN subnets (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`, `169.254.0.0/16`) while keeping local development and first-party router/NAS pages working. Blocked attempts are counted and listed in the popup.
- **WebRTC Local-IP Leak Protection**: enforces Chrome's `disable_non_proxied_udp` privacy policy.
- **Zero-Open-Port Sync**: communicates with PulseBar exclusively over **Chrome Native Messaging** (`dev.gaecoli.pulsebar` over stdio) — PulseBar never opens a localhost HTTP port that external pages could scan, and the extension leaves zero `data-*` attributes on `<html>`.
- **Optional Egress Timezone Alignment**: syncs with your current egress region when toggled on.

**How to load in Chrome / Brave / Arc / Edge (15 seconds):**
1. Click **Enable 0-Port Sync** + **Reveal Extension** in PulseBar → *System Health → Chrome Privacy Shield* (or run `pulsebar chrome-shield install`).
2. Open `chrome://extensions`, enable **Developer mode**, click **Load unpacked**, and select the revealed `chrome-ext` folder.
3. Or click **Isolated Browser** in PulseBar *Overview* to launch a clean Chrome profile with the extension pre-loaded automatically.

---

## Install

```bash
# Homebrew (recommended — Apple Silicon & Intel universal binary)
brew install --cask gaecoli/tap/pulsebar

# Upgrade via Homebrew
brew update && brew upgrade --cask gaecoli/tap/pulsebar
```

Or install with one command:

```bash
curl -fsSL https://raw.githubusercontent.com/gaecoli/pulsebar/main/scripts/install.sh | bash
```

Or build from source (macOS 14+ & Xcode CLI tools):

```bash
git clone https://github.com/gaecoli/pulsebar.git && cd pulsebar
make test              # 846 isolated regression tests + 34 incremental checks
make install-menubar   # builds & installs /Applications/PulseBar.app
```

---

## Headless CLI

Every build includes a zero-AppKit CLI symlinked at `pulsebar`:

```bash
pulsebar status            # Snapshot host metrics
pulsebar ai [--csv|--md]   # Today's AI usage, estimated spend & quotas
pulsebar doctor            # 9-point local health check (~6.8 ms)
pulsebar analyze ~         # Fast POSIX disk usage breakdown
pulsebar uninstall list    # Parallel app & associated data scan
pulsebar purge --dry-run   # Preview rebuildable build artifacts (~3.9 ms)
pulsebar startup           # List user LaunchAgents
pulsebar ports             # Audit listening TCP ports (LAN-exposed vs loopback)
pulsebar chrome-shield install  # Register zero-open-port Chrome Native Messaging host
```

---

## Performance

Measured on Apple Silicon (macOS 14+, Release `-O -whole-module-optimization`, `v2.2.23`):

| Metric | Measured |
|---|---:|
| Idle Host CPU (quiet background) | **`0.39%`** of 1 core (`~0.03%` total) |
| Idle Host `phys_footprint` | **`14 MB`** (peak `14 MB`, 5 threads) |
| Sync telemetry tick (CPU + Mem + Net + Load + Idle) | **P50 `0.486 ms` · P99 `0.504 ms`** (`0/100 >5ms`) |
| `pulsebar purge --dry-run` / `pulsebar doctor` (CLI cold) | **`3.9 ms`** / **`6.8 ms`** |
| App bundle (`arm64` / `universal`) | **`5.6 MB`** / **`9.6 MB`** (incl. 88 Retina AI icons; `4.9 MB` ZIP) |
| Automated regressions (`make test`) | **`846 passed, 0 failed`** + **`34/34`** incremental |

---

## 中文说明

**PulseBar** 是纯 Swift 单二进制 macOS 菜单栏系统与 AI 用量座舱：采用「纯 AppKit 轻量宿主机 + 按需 SwiftUI 面板（关窗 15 秒自动退出释放内存）」架构，无后台守护进程、零遥测、中英双语即时切换。

- **核心能力**：实时系统监控与通俗进程解释 · **14 款 AI 编码工具**本地用量/费用/项目归因与 **44 套官方品牌图标**配额面板 · POSIX 磁盘透视（面积图/柱状图/大文件/查重）· 智能应用卸载 · 开机启动项与**本地端口暴露面审计**（区分 `0.0.0.0` 对外暴露与 `127.0.0.1` 仅本机）· 内置 **Chrome 隐私盾（MV3）**（拦截公网网页扫描 `localhost` / 局域网端口、WebRTC 防内网 IP 泄漏、零开放端口 Native Messaging 联动）· 外接显示器 DDC/CI / 音频 / 蓝牙小电池控制 · 刘海屏菜单栏图标查找器（`⌘K`）。
- **性能与安全**：常驻内存 **`14 MB`**、静默 CPU **`0.39%`**、核心同步采样 P99 **`0.50 ms`**、`doctor` 自检 **`6.8 ms`**；`0600` 本地账本、`AT_SYMLINK_NOFOLLOW`、`SHA-256` 升级校验、全部高风险操作默认取消二次确认。
- **安装**：
  ```bash
  brew install --cask gaecoli/tap/pulsebar
  # 或一键脚本
  curl -fsSL https://raw.githubusercontent.com/gaecoli/pulsebar/main/scripts/install.sh | bash
  ```

## License

MIT © [gaecoli](https://github.com/gaecoli)
