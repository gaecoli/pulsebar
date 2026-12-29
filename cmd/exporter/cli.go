package main

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"

	"pulsebar/internal/cursor"
	"pulsebar/internal/model"
)

func daemonIPCClient(cacheDir string, timeout time.Duration) *http.Client {
	sockPath := filepath.Join(cacheDir, "pulsebar.sock")
	if _, err := os.Stat(sockPath); err == nil {
		return &http.Client{
			Timeout: timeout,
			Transport: &http.Transport{
				DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
					var d net.Dialer
					return d.DialContext(ctx, "unix", sockPath)
				},
			},
		}
	}
	return &http.Client{Timeout: timeout}
}

func fetchDaemonJSON(cacheDir, path string, dst any) error {
	client := daemonIPCClient(cacheDir, 2*time.Second)
	resp, err := client.Get("http://localhost" + path)
	if err != nil {
		resp, err = (&http.Client{Timeout: 2 * time.Second}).Get("http://127.0.0.1:9199" + path)
		if err != nil {
			return err
		}
	}
	defer resp.Body.Close()
	b, err := io.ReadAll(resp.Body)
	if err != nil {
		return err
	}
	return json.Unmarshal(b, dst)
}

func runSubcommand(cmd string) bool {
	home, err := os.UserHomeDir()
	if err != nil {
		fmt.Fprintf(os.Stderr, "cannot determine home dir: %v\n", err)
		os.Exit(1)
	}
	cacheDir := filepath.Join(home, ".cache", "pulsebar")
	switch cmd {
	case "status":
		runStatus(cacheDir)
		return true
	case "doctor":
		runDoctor(cacheDir)
		return true
	case "report":
		runReport(cacheDir)
		return true
	case "help", "-h", "--help":
		printUsage()
		return true
	default:
		return false
	}
}

func printUsage() {
	fmt.Print(`pulsebar - Local-First AI & Host Telemetry Agent

Usage:
  pulsebar [flags]         Run daemon (default: 127.0.0.1:9199)
  pulsebar status          Show live host, AI tokens, quotas & Surge summary
  pulsebar doctor          Run read-only health, permission & integrity diagnostics
  pulsebar report          Generate a 7-day Markdown summary
`)
}

func runStatus(cacheDir string) {
	var live model.LiveSnapshot
	if err := fetchDaemonJSON(cacheDir, "/api/v1/live?host=1", &live); err != nil {
		fmt.Fprintf(os.Stderr, "cannot connect to pulsebar daemon: %v\n", err)
		os.Exit(1)
	}

	var detail model.DetailSnapshot
	hasDetail := fetchDaemonJSON(cacheDir, "/api/v1/detail", &detail) == nil

	// Optional live daemon check
	daemonState := "OFFLINE"
	client := daemonIPCClient(cacheDir, 800*time.Millisecond)
	if resp, err := client.Get("http://localhost/healthz"); err == nil {
		var hz map[string]any
		if json.NewDecoder(resp.Body).Decode(&hz) == nil && hz["ok"] == true {
			daemonState = fmt.Sprintf("ONLINE (RSS %.1f MB, Heap %.2f MB, up %vs)",
				hz["rss_mb"], hz["heap_mb"], hz["uptime_s"])
		}
		_ = resp.Body.Close()
	}

	h := live.Host
	fmt.Printf("━━━ %s ━━━  Daemon: %s\n", h.DeviceLabel, daemonState)
	fmt.Printf("Presence : %-8s (locked=%v, idle=%ds) | Watch: %s (%d FDs) | TS: %s\n",
		h.Presence, h.ScreenLocked, h.IdleSeconds, live.WatchMode, live.WatchedFDs, live.TS)
	fmt.Printf("Hardware : CPU %5.1f%% (%d cores, load %.2f) | Mem %5.1f%% / %.0fGB | Disk %5.1f%% (%.1f/%.1fGB, free %.1fGB)\n",
		h.CPUUsedPct, h.CPUCores, h.Load1, h.MemUsedPct, h.MemTotalGB, h.DiskUsedPct, h.DiskUsedGB, h.DiskTotalGB, h.DiskFreeGB)
	fmt.Printf("Net/Batt : ↓ %.1f KB/s  ↑ %.1f KB/s | Battery %d%% (charging=%v, health=%d%%, cycles=%d)\n",
		h.NetRxKBps, h.NetTxKBps, h.BatteryPct, h.Charging, h.BatteryHealthPct, h.BatteryCycles)

	fmt.Printf("\n━━━ Today AI Usage (%s) ━━━\n", live.Today.Date)
	fmt.Printf("Totals   : Events=%d | In=%s | Out=%s | CacheRead=%s (Hit %.1f%%)\n",
		live.Today.Total.Events, fmtTok(live.Today.Total.Input), fmtTok(live.Today.Total.Output),
		fmtTok(live.Today.Total.CacheRead), live.Today.CacheHitRatePct)
	fmt.Printf("Est. USD : $%.2f  (Prompt Cache saved $%.2f)\n",
		live.CostToday.TodayUSD, live.CostToday.TodayCacheSavedUSD)
	if len(live.TodayByModel) > 0 {
		fmt.Println("By Model :")
		for _, m := range live.TodayByModel {
			fmt.Printf("  %-11s %-26s | In %-7s Out %-6s Cache %-8s | Hit %5.1f%% | $%5.2f (saved $%.2f) | %d calls\n",
				m.Tool, m.Model, fmtTok(m.Input), fmtTok(m.Output), fmtTok(m.CacheRead),
				m.CacheHitRatePct, m.USD, m.CacheSavedUSD, m.Events)
		}
	}

	if hasDetail && len(detail.Quotas) > 0 {
		fmt.Println("\n━━━ Quotas & Balances ━━━")
		for _, q := range detail.Quotas {
			switch {
			case q.BalanceCNY != nil:
				extra := ""
				if q.SpentTodayCNY != nil {
					extra = fmt.Sprintf(" | 今日实花 ¥%.2f", *q.SpentTodayCNY)
				}
				if q.Spent7dCNY != nil {
					extra += fmt.Sprintf(" (7日 ¥%.2f)", *q.Spent7dCNY)
				}
				fmt.Printf("  %-12s %-22s | Balance: ¥%.2f%s (%s)\n", q.Provider, q.Account, *q.BalanceCNY, extra, q.Status)
			case len(q.Buckets) > 0:
				var parts []string
				for k, v := range q.Buckets {
					parts = append(parts, fmt.Sprintf("%s=%.0f%%", k, v))
				}
				fmt.Printf("  %-12s %-22s | %s (%s)\n", q.Provider, q.Account, strings.Join(parts, ", "), q.PlanType)
			default:
				burn := ""
				if q.BurnRatePctHr > 0 {
					burn = fmt.Sprintf(" | 速率 %.1f%%/h", q.BurnRatePctHr)
					if q.EstExhaustMins > 0 {
						burn += fmt.Sprintf(" (预计 %dm 触顶)", q.EstExhaustMins)
					}
				}
				fmt.Printf("  %-12s %-22s | 5h: %3.0f%%  7d: %3.0f%%%s  (%s)\n",
					q.Provider, q.Account, q.FiveHourUsed, q.WeeklyUsed, burn, q.Status)
			}
		}
	}

	if hasDetail && detail.Network != nil && len(detail.Network.Nodes) > 0 {
		activeSummary := "active"
		if detail.Network.AIExitTZ != nil && detail.Network.AIExitTZ.Node != "" {
			activeSummary = fmt.Sprintf("AI=%s (%s)", detail.Network.AIExitTZ.Node, detail.Network.AIExitTZ.TZ)
		}
		fmt.Printf("\n━━━ Surge Network (%s) ━━━\n", activeSummary)
		for _, n := range detail.Network.Nodes {
			dot := "🟢"
			if n.Level == "orange" {
				dot = "🟠"
			} else if n.Level == "red" {
				dot = "🔴"
			}
			upStr := "   -  "
			if n.Uptime24hPct != nil {
				upStr = fmt.Sprintf("%5.1f%%", *n.Uptime24hPct)
			}
			if n.OK {
				fmt.Printf("  %s %-10s [%-6s] %4dms (tcp %3dms) | 24h %s | %s\n",
					dot, n.Name, n.Group, n.RTTMs, n.TCPMs, upStr, n.Slots24h)
			} else {
				fmt.Printf("  %s %-10s [%-6s]  ERR  %-18s | 24h %s | %s\n",
					dot, n.Name, n.Group, n.Error, upStr, n.Slots24h)
			}
		}
	}

	if len(live.Alerts) > 0 {
		fmt.Println("\n━━━ Alerts ━━━")
		for _, a := range live.Alerts {
			fmt.Printf("  [%s/%s] %s\n", strings.ToUpper(a.Level), a.Category, a.Message)
		}
	}
}

func runDoctor(cacheDir string) {
	issues := 0
	ok := func(label, detail string) { fmt.Printf("[PASS] %-24s %s\n", label, detail) }
	warn := func(label, detail string) { issues++; fmt.Printf("[WARN] %-24s %s\n", label, detail) }

	// 1. Daemon HTTP health & security check
	client := &http.Client{Timeout: 1 * time.Second}
	if resp, err := client.Get("http://127.0.0.1:9199/healthz"); err == nil {
		_ = resp.Body.Close()
		if resp.StatusCode == 200 {
			ok("Daemon HTTP (127.0.0.1)", "listening and healthy")
		} else {
			warn("Daemon HTTP (127.0.0.1)", fmt.Sprintf("status %d", resp.StatusCode))
		}
	} else {
		warn("Daemon HTTP (127.0.0.1)", "not reachable (LaunchAgent stopped?)")
	}

	// Verify POST is rejected (read-only guard)
	if resp, err := client.Post("http://127.0.0.1:9199/api/v1/live", "application/json", nil); err == nil {
		_ = resp.Body.Close()
		if resp.StatusCode == http.StatusMethodNotAllowed {
			ok("HTTP Read-Only Guard", "POST rejected with 405")
		} else {
			warn("HTTP Read-Only Guard", fmt.Sprintf("POST returned %d", resp.StatusCode))
		}
	}

	// 2. Check Unix socket + state.json permissions & zero-churn cache health
	sockPath := filepath.Join(cacheDir, "pulsebar.sock")
	if fi, err := os.Lstat(sockPath); err == nil {
		perm := fi.Mode().Perm()
		if perm&0o077 != 0 {
			warn("Unix Socket IPC", fmt.Sprintf("mode %04o too open (want 0600)", perm))
		} else {
			ok("Unix Socket IPC", fmt.Sprintf("mode %04o, zero-disk-churn active", perm))
		}
	} else {
		warn("Unix Socket IPC", "pulsebar.sock not found")
	}

	for _, fn := range []string{"state.json", "exporter.lock"} {
		p := filepath.Join(cacheDir, fn)
		fi, err := os.Lstat(p)
		if err != nil {
			warn("File "+fn, "missing")
			continue
		}
		if fi.Mode()&os.ModeSymlink != 0 {
			warn("File "+fn, "is a symlink!")
			continue
		}
		perm := fi.Mode().Perm()
		age := time.Since(fi.ModTime()).Round(time.Second)
		if perm&0o077 != 0 {
			warn("File "+fn, fmt.Sprintf("mode %04o too open (want 0600), size %dB", perm, fi.Size()))
		} else {
			ok("File "+fn, fmt.Sprintf("mode %04o, %dB, updated %s ago", perm, fi.Size(), age))
		}
	}

	// 3. Validate state.json JSON integrity
	if st, err := cursor.Load(filepath.Join(cacheDir, "state.json")); err == nil {
		ok("State Ledger Integrity", fmt.Sprintf("v%d, tz=%s, files=%d, buckets=%d",
			st.Version, st.Timezone, len(st.Files), len(st.Buckets)))
	} else {
		warn("State Ledger Integrity", err.Error())
	}

	// 4. Optional integrations
	if _, err := os.Stat("/Applications/Surge.app/Contents/Applications/surge-cli"); err == nil {
		ok("Surge CLI", "detected")
	} else {
		ok("Surge CLI", "not installed (optional, skipped cleanly)")
	}
	if p, err := exec.LookPath("orca"); err == nil {
		ok("Orca CLI", "detected at "+p)
	} else {
		ok("Orca CLI", "not installed (optional, skipped cleanly)")
	}

	// 5. Provider health from in-memory daemon IPC
	var detail model.DetailSnapshot
	if fetchDaemonJSON(cacheDir, "/api/v1/detail", &detail) == nil && len(detail.CollectorMeta.ProviderHealth) > 0 {
		var active []string
		for _, ph := range detail.CollectorMeta.ProviderHealth {
			active = append(active, fmt.Sprintf("%s:%s(%d)", ph.Provider, ph.Status, ph.EventsTotal))
		}
		ok("Providers", strings.Join(active, " "))
	}

	// 6. Universal Surge QUIC/UDP Guard Inspection (read-only, zero hardcoded group names)
	home, _ := os.UserHomeDir()
	surgeDir := filepath.Join(home, "Library", "Application Support", "Surge", "Profiles")
	var surgeConfPath string
	if entries, err := os.ReadDir(surgeDir); err == nil {
		var latestMod time.Time
		for _, e := range entries {
			if !e.IsDir() && strings.HasSuffix(e.Name(), ".conf") {
				if fi, err := e.Info(); err == nil && fi.ModTime().After(latestMod) {
					latestMod = fi.ModTime()
					surgeConfPath = filepath.Join(surgeDir, e.Name())
				}
			}
		}
	}
	if surgeConfPath != "" {
		if b, err := os.ReadFile(surgeConfPath); err == nil {
			cfg := string(b)
			if strings.Contains(cfg, "udp-policy-not-supported-behaviour = REJECT") {
				ok("Surge UDP Guard", "REJECT on unsupported UDP (no QUIC direct leak)")
			} else {
				warn("Surge UDP Guard", "missing udp-policy-not-supported-behaviour = REJECT")
			}
		}
	}

	// Check for global unicast IPv6 leak using Go stdlib
	var pubIPv6 []string
	if addrs, err := net.InterfaceAddrs(); err == nil {
		for _, a := range addrs {
			if ipnet, okAddr := a.(*net.IPNet); okAddr && ipnet.IP.To4() == nil && ipnet.IP.IsGlobalUnicast() && !ipnet.IP.IsPrivate() {
				pubIPv6 = append(pubIPv6, ipnet.IP.String())
			}
		}
	}
	if len(pubIPv6) == 0 {
		ok("IPv6 Leak Check", "no public IPv6 bound (zero IPv6 leak)")
	} else {
		warn("IPv6 Leak Check", fmt.Sprintf("public IPv6 active: %s", strings.Join(pubIPv6, ", ")))
	}

	if os.Getenv("TZ") == "" {
		ok("Zero-Invasion TZ", "global TZ unset (isolated per-app only)")
	} else {
		ok("Zero-Invasion TZ", "running inside isolated TZ="+os.Getenv("TZ"))
	}

	extCandidates := []string{
		"/Applications/PulseBar.app/Contents/Resources/chrome-ext",
		filepath.Join(".", "chrome-ext"),
	}
	for _, extDir := range extCandidates {
		if _, err1 := os.Stat(filepath.Join(extDir, "manifest.json")); err1 == nil {
			if _, err2 := os.Stat(filepath.Join(extDir, "rules_lang.json")); err2 == nil {
				ok("Chrome AI Shield", "MV3 TZ + WebRTC + Accept-Language ready")
			} else {
				warn("Chrome AI Shield", "missing rules_lang.json")
			}
			break
		}
	}

	fmt.Println()
	if issues == 0 {
		fmt.Println("Doctor Summary: ALL CHECKS PASSED (0 warnings)")
	} else {
		fmt.Printf("Doctor Summary: %d warning(s) found\n", issues)
	}
}

func runReport(cacheDir string) {
	var live model.LiveSnapshot
	var detail model.DetailSnapshot
	_ = fetchDaemonJSON(cacheDir, "/api/v1/live?host=1", &live)
	_ = fetchDaemonJSON(cacheDir, "/api/v1/detail", &detail)

	fmt.Printf("# 个人算力与网络周报（%s）\n\n", time.Now().Format("2006-01-02"))
	fmt.Printf("## 1. 宿主机概览（%s）\n", live.Host.DeviceLabel)
	fmt.Printf("- CPU: `%.1f%%`（%d核） | 内存: `%.1f%% / %.0f GB` | 磁盘: `%.1f%%`（余 `%.1f GB`）\n\n",
		live.Host.CPUUsedPct, live.Host.CPUCores, live.Host.MemUsedPct, live.Host.MemTotalGB,
		live.Host.DiskUsedPct, live.Host.DiskFreeGB)

	fmt.Println("## 2. 近 7 天 AI 算力与省钱战绩")
	var tot7In, tot7Out, tot7CR, tot7Evt int64
	for _, d := range detail.Last7Days {
		tot7In += d.Total.Input
		tot7Out += d.Total.Output
		tot7CR += d.Total.CacheRead
		tot7Evt += d.Total.Events
	}
	fmt.Printf("- **近 7 天总计**：`%d` 次调用 | Input `%s` | Output `%s` | Cache Read `%s`\n",
		tot7Evt, fmtTok(tot7In), fmtTok(tot7Out), fmtTok(tot7CR))
	if detail.Cost != nil {
		fmt.Printf("- **今日等效 API 价值**：`$%.2f`（Prompt Cache 省 `$%.2f`）\n",
			detail.Cost.TodayUSD, detail.Cost.TodayCacheSavedUSD)
		fmt.Printf("- **近 30 天等效价值**：`$%.2f`（Prompt Cache 省 `$%.2f`）\n",
			detail.Cost.Last30dUSD, detail.Cost.Last30dCacheSavedUSD)
	}
	if len(detail.AllByModel) > 0 {
		fmt.Println("\n### Top 5 常用模型（历史累计）")
		fmt.Println("| 工具 | 模型 | 总调用 | 缓存命中 | 等效价值 | 缓存省钱 |")
		fmt.Println("|---|---|---:|---:|---:|---:|")
		for i, m := range detail.AllByModel {
			if i >= 5 {
				break
			}
			fmt.Printf("| %s | `%s` | %d | %.1f%% | $%.2f | $%.2f |\n",
				m.Tool, m.Model, m.Events, m.CacheHitRatePct, m.USD, m.CacheSavedUSD)
		}
	}

	if len(detail.Quotas) > 0 {
		fmt.Println("\n## 3. 配额与余额")
		for _, q := range detail.Quotas {
			if q.BalanceCNY != nil {
				st, s7 := 0.0, 0.0
				if q.SpentTodayCNY != nil {
					st = *q.SpentTodayCNY
				}
				if q.Spent7dCNY != nil {
					s7 = *q.Spent7dCNY
				}
				fmt.Printf("- **%s**：余额 `¥%.2f`（今日实花 `¥%.2f` / 7日 `¥%.2f`）\n", q.Provider, *q.BalanceCNY, st, s7)
			} else if q.Provider == "antigravity" {
				fmt.Printf("- **Antigravity (%s)**：5h `%.0f%%` / 7d `%.0f%%`\n", q.Account, q.FiveHourUsed, q.WeeklyUsed)
			}
		}
	}

	if detail.Network != nil && len(detail.Network.Nodes) > 0 {
		fmt.Println("\n## 4. Surge 节点 24h 稳定性")
		fmt.Println("| 节点 | 分组 | 状态 | 实时延迟 | 24h 可用率 |")
		fmt.Println("|---|---|---|---:|---:|")
		for _, n := range detail.Network.Nodes {
			rtt := n.Error
			if n.OK {
				rtt = fmt.Sprintf("%dms", n.RTTMs)
			}
			up := "-"
			if n.Uptime24hPct != nil {
				up = fmt.Sprintf("%.1f%%", *n.Uptime24hPct)
			}
			fmt.Printf("| %s | %s | %s | %s | %s |\n", n.Name, n.Group, n.Level, rtt, up)
		}
	}
}

func fmtTok(n int64) string {
	switch {
	case n >= 1_000_000:
		return fmt.Sprintf("%.2fM", float64(n)/1e6)
	case n >= 1_000:
		return fmt.Sprintf("%.1fK", float64(n)/1e3)
	default:
		return fmt.Sprintf("%d", n)
	}
}
