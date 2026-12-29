package main

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"flag"
	"fmt"
	"log"
	"net"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"runtime"
	"runtime/debug"
	"strings"
	"sync"
	"syscall"
	"time"

	"pulsebar/internal/collector"
	_ "pulsebar/internal/collector/providers"
	"pulsebar/internal/cursor"
	"pulsebar/internal/host"
	"pulsebar/internal/model"
	"pulsebar/internal/sanitize"
	"pulsebar/internal/watcher"
)

type quotaSample struct {
	at   time.Time
	used float64
}

type tokenSample struct {
	at     time.Time
	tokens int64
	events int64
}

type Server struct {
	refreshMu          sync.Mutex
	mu                 sync.RWMutex
	engine             *collector.Engine
	kw                 *watcher.KqueueWatcher
	deviceLabel        string
	authToken          string
	corsOrigin         string
	strictPrivacy      bool
	outPath            string
	compactPath        string
	lastAgentActiveAt  time.Time
	lastManualRefresh  time.Time
	lastSlowRefresh    time.Time
	lastDiskFlush      time.Time
	quotaHist          map[string][]quotaSample
	tokenHist          []tokenSample
	summaryBytes       []byte
	compactBytes       []byte
	liveBytes          []byte
	detailBytes        []byte
	liveHash           string
	detailHash         string
	summaryHash        string
	summary            model.SummaryResponse
	quotas             []model.QuotaInfo
	netSnap            *model.NetSnapshot
}

func shortHash(b []byte) string {
	sum := sha256.Sum256(b)
	return hex.EncodeToString(sum[:6])
}

func buildAlerts(h model.HostStatus, quotas []model.QuotaInfo, net *model.NetSnapshot, spikeAlert string) []model.AlertItem {
	var alerts []model.AlertItem
	if spikeAlert != "" {
		alerts = append(alerts, model.AlertItem{
			Level:    "warn",
			Category: "agent",
			Message:  spikeAlert,
		})
	}
	if h.DiskUsedPct >= 85 {
		alerts = append(alerts, model.AlertItem{
			Level:    "warn",
			Category: "host",
			Message:  fmt.Sprintf("磁盘占用偏高 %.1f%%（剩余 %.1f GB）", h.DiskUsedPct, h.DiskFreeGB),
		})
	}
	for _, q := range quotas {
		if q.FiveHourUsed >= 80 {
			alerts = append(alerts, model.AlertItem{
				Level:    "warn",
				Category: "quota",
				Message:  fmt.Sprintf("%s (%s) 5h 额度已用 %.0f%%", q.Provider, q.Account, q.FiveHourUsed),
			})
		} else if q.EstExhaustMins > 0 && q.EstExhaustMins < 60 {
			alerts = append(alerts, model.AlertItem{
				Level:    "warn",
				Category: "quota",
				Message:  fmt.Sprintf("%s (%s) 按当前速率约 %d 分钟后触顶，建议准备切号", q.Provider, q.Account, q.EstExhaustMins),
			})
		}
		if q.BalanceCNY != nil && *q.BalanceCNY < 5.0 {
			alerts = append(alerts, model.AlertItem{
				Level:    "warn",
				Category: "quota",
				Message:  fmt.Sprintf("%s 余额偏低 ¥%.2f", q.Provider, *q.BalanceCNY),
			})
		}
	}
	if net != nil {
		for _, n := range net.Nodes {
			if !n.OK {
				alerts = append(alerts, model.AlertItem{
					Level:    "error",
					Category: "network",
					Message:  fmt.Sprintf("节点 %s (%s) 异常: %s", n.Name, n.Group, n.Error),
				})
			}
		}
	}
	return alerts
}

// updateQuotaAnalytics tracks DeepSeek daily spend and Antigravity 5h burn-rate prediction.
func (s *Server) updateQuotaAnalytics(quotas []model.QuotaInfo, now time.Time) {
	if s.quotaHist == nil {
		s.quotaHist = make(map[string][]quotaSample)
	}
	cutoff := now.Add(-1 * time.Hour)
	for i := range quotas {
		q := &quotas[i]
		if q.BalanceCNY != nil {
			st, s7 := s.engine.State.RecordBalance(q.Provider, *q.BalanceCNY, now)
			q.SpentTodayCNY = &st
			q.Spent7dCNY = &s7
		}
		if q.Provider == "antigravity" && q.FiveHourUsed > 0 && q.FiveHourUsed < 100 {
			key := q.Provider + "|" + q.Account
			hist := s.quotaHist[key]
			// Prune samples older than 1h or from a previous reset window (used dropped)
			kept := hist[:0]
			for _, smp := range hist {
				if smp.at.After(cutoff) && smp.used <= q.FiveHourUsed {
					kept = append(kept, smp)
				}
			}
			kept = append(kept, quotaSample{at: now, used: q.FiveHourUsed})
			if len(kept) > 16 {
				kept = kept[len(kept)-16:]
			}
			s.quotaHist[key] = kept

			if len(kept) >= 2 {
				oldest := kept[0]
				dtHr := now.Sub(oldest.at).Hours()
				dPct := q.FiveHourUsed - oldest.used
				if dtHr >= 0.08 && dPct > 0.5 {
					rate := dPct / dtHr
					q.BurnRatePctHr = float64(int64(rate*10+0.5)) / 10.0
					minsLeft := int((100.0 - q.FiveHourUsed) / rate * 60.0)
					if minsLeft > 0 {
						// Only flag exhaustion if it would happen BEFORE the 5h window resets
						resetOK := true
						if q.FiveHourReset > 0 {
							resetAt := time.UnixMilli(q.FiveHourReset)
							if now.Add(time.Duration(minsLeft) * time.Minute).After(resetAt) {
								resetOK = false
							}
						}
						if resetOK {
							q.EstExhaustMins = minsLeft
						}
					}
				}
			}
		}
	}
}

// detectRunawaySpike flags abnormal 5-minute token or call bursts (e.g. stuck agent loop).
func (s *Server) detectRunawaySpike(now time.Time, today model.DaySummary) string {
	curTok := today.Total.Total()
	curEvt := today.Total.Events
	cutoff := now.Add(-5 * time.Minute)
	kept := s.tokenHist[:0]
	for _, smp := range s.tokenHist {
		if smp.at.After(cutoff) && smp.tokens <= curTok && smp.events <= curEvt {
			kept = append(kept, smp)
		}
	}
	kept = append(kept, tokenSample{at: now, tokens: curTok, events: curEvt})
	if len(kept) > 20 {
		kept = kept[len(kept)-20:]
	}
	s.tokenHist = kept
	if len(kept) < 2 {
		return ""
	}
	dTok := curTok - kept[0].tokens
	dEvt := curEvt - kept[0].events
	if dTok >= 10_000_000 || dEvt >= 35 {
		return fmt.Sprintf("AI 疑似死循环：近5分钟骤增 +%d 次调用 / +%.1fM Token", dEvt, float64(dTok)/1e6)
	}
	return ""
}

func (s *Server) refreshAll(includeSlow bool, refreshHost bool, changedPaths ...string) {
	s.refreshMu.Lock()
	defer s.refreshMu.Unlock()

	var scanMs int64
	var changed bool
	if len(changedPaths) > 0 && !includeSlow {
		scanMs, changed = s.engine.ScanPaths(changedPaths)
	} else {
		scanMs, changed = s.engine.ScanIncremental()
	}
	if changed {
		s.lastAgentActiveAt = time.Now()
		if s.lastDiskFlush.IsZero() || time.Since(s.lastDiskFlush) >= 30*time.Second {
			s.lastDiskFlush = time.Now()
			s.engine.FlushState()
		}
	}
	watchedFDs := 0
	watchMode := "60s-poll"
	if s.kw != nil {
		if includeSlow || s.kw.WatchedCount() == 0 {
			watchedFDs = s.kw.Sync(s.engine.WatchTargets(48))
		} else {
			watchedFDs = s.kw.WatchedCount()
		}
		watchMode = "kqueue+60s-fallback"
	}

	recentAgentActive := !s.lastAgentActiveAt.IsZero() && time.Since(s.lastAgentActiveAt) < 5*time.Minute

	s.mu.RLock()
	needSlow := includeSlow || len(s.quotas) == 0
	curQuotas := s.quotas
	curNet := s.netSnap
	curHost := s.summary.Host
	s.mu.RUnlock()

	// Only collect host metrics when explicitly requested (e.g. CLI --once or ?host=1);
	// Swift UI collects 100% of host metrics in-process via Mach/IOKit with zero subprocesses!
	h := curHost
	if refreshHost {
		h = host.CollectHostStatus(s.deviceLabel, recentAgentActive)
	} else {
		if h.DeviceLabel == "" {
			h.DeviceLabel = s.deviceLabel
			h.Online = true
			h.CPUCores = runtime.NumCPU()
		}
		if recentAgentActive && h.Presence != "active" {
			h.Presence = "working"
		}
	}

	// Run slow external CLI calls (orca / surge-cli) outside s.mu.Lock() so HTTP endpoints never stall.
	if needSlow {
		nowSlow := time.Now()
		if q := s.engine.FetchOrcaQuotas(); len(q) > 0 {
			s.updateQuotaAnalytics(q, nowSlow)
			curQuotas = q
		}
		curNet = host.CollectSurgeSnapshot()
		if curNet != nil && curNet.SurgeRunning {
			for i := range curNet.Nodes {
				s.engine.State.RecordNodeProbe(curNet.Nodes[i].Name, curNet.Nodes[i].Level, nowSlow)
			}
			s.engine.FlushState()
		}
	}
	if curNet != nil {
		nowLocal := time.Now()
		for i := range curNet.Nodes {
			slots, up := s.engine.State.BuildNode24hHeatmap(curNet.Nodes[i].Name, nowLocal)
			curNet.Nodes[i].Slots24h = slots
			curNet.Nodes[i].Uptime24hPct = up
		}
	}

	grand, today, last7, last30, byTool, byToolModel := s.engine.BuildRollups()
	costSummary := s.engine.EstimateCostSummary()
	todayModels, allModels := s.engine.BuildModelRankings()

	now := time.Now()
	resp := model.SummaryResponse{
		SchemaVersion: 2,
		GeneratedAt:   now,
		Host:          h,
		Quotas:        curQuotas,
		Network:       curNet,
		Cost:          costSummary,
		GrandTotal:    grand,
		Today:         today,
		TodayByModel:  todayModels,
		AllByModel:    allModels,
		Last7Days:     last7,
		Last30Days:    last30,
		ByTool:        byTool,
		ByToolModel:   byToolModel,
		CollectorMeta: model.CollectorMeta{
			FilesTracked:   len(s.engine.State.Files),
			WatchedFDs:     watchedFDs,
			WatchMode:      watchMode,
			Timezone:       s.engine.State.Timezone,
			LastScanMs:     scanMs,
			LastScanAt:     s.engine.State.LastScanAt,
			DedupeMode:     collector.DedupeSummary(),
			ExactNote:      "Zero double-counting; kqueue event-driven + incremental byte-offset cursor",
			ProviderHealth: s.engine.BuildProviderHealth(today, byTool),
		},
	}
	sanitize.SummaryResponse(&resp, s.strictPrivacy)
	spikeAlert := s.detectRunawaySpike(now, today)
	resp.Alerts = buildAlerts(resp.Host, resp.Quotas, resp.Network, spikeAlert)

	// Build strongly-typed hot (live.json) & warm (detail.json) DTOs + stable content hashes (excluding ts)
	costToday := model.CostTodayDTO{
		TodayUSD:           resp.Cost.TodayUSD,
		TodayCacheSavedUSD: resp.Cost.TodayCacheSavedUSD,
	}
	liveDTO := model.LiveSnapshot{
		SchemaVersion: 2,
		Host:          resp.Host,
		Today:         resp.Today,
		TodayByModel:  resp.TodayByModel,
		CostToday:     costToday,
		Alerts:        resp.Alerts,
		WatchMode:     watchMode,
		WatchedFDs:    watchedFDs,
	}
	liveCore, _ := json.Marshal(liveDTO)
	liveHash := shortHash(liveCore)
	liveDTO.ContentHash = liveHash
	liveDTO.TS = now.Format(time.RFC3339)
	liveBytes, _ := json.Marshal(liveDTO)
	liveBytes = sanitize.RedactJSONBytes(liveBytes)

	nonEmpty7 := make([]model.DaySummary, 0, 7)
	for _, d := range last7 {
		if d.Total.Total() > 0 || d.Date == today.Date {
			nonEmpty7 = append(nonEmpty7, d)
		}
	}
	detailDTO := model.DetailSnapshot{
		SchemaVersion: 2,
		Quotas:        resp.Quotas,
		Network:       resp.Network,
		Cost:          resp.Cost,
		Last7Days:     nonEmpty7,
		ByTool:        resp.ByTool,
		AllByModel:    resp.AllByModel,
		Grand:         resp.GrandTotal,
	}
	detailCore, _ := json.Marshal(detailDTO)
	detailHash := shortHash(detailCore)
	detailDTO.ContentHash = detailHash
	detailDTO.TS = now.Format(time.RFC3339)
	detailDTO.CollectorMeta = resp.CollectorMeta
	detailBytes, _ := json.Marshal(detailDTO)
	detailBytes = sanitize.RedactJSONBytes(detailBytes)

	resp.ContentHash = shortHash(append(liveCore, detailCore...))
	b, _ := json.Marshal(resp)
	b = sanitize.RedactJSONBytes(b)

	compactDTO := model.CompactSnapshot{
		SchemaVersion: 2,
		ContentHash:   resp.ContentHash,
		TS:            now.Format(time.RFC3339),
		Host:          resp.Host,
		Quotas:        resp.Quotas,
		Network:       resp.Network,
		Cost:          resp.Cost,
		Alerts:        resp.Alerts,
		Grand:         resp.GrandTotal,
		Today:         resp.Today,
		TodayByModel:  resp.TodayByModel,
		Last7Days:     nonEmpty7,
		ByTool:        resp.ByTool,
		ScanMs:        resp.CollectorMeta.LastScanMs,
		Files:         resp.CollectorMeta.FilesTracked,
		WatchMode:     watchMode,
	}
	cb, _ := json.Marshal(compactDTO)
	cb = sanitize.RedactJSONBytes(cb)

	s.mu.Lock()
	s.quotas = curQuotas
	s.netSnap = curNet
	s.summary = resp
	s.summaryBytes = b
	s.compactBytes = cb
	s.liveBytes = liveBytes
	s.detailBytes = detailBytes
	s.liveHash = liveHash
	s.detailHash = detailHash
	s.summaryHash = resp.ContentHash
	outPath := s.outPath
	compactPath := s.compactPath
	s.mu.Unlock()

	// Zero background SSD wear: snapshots stay 100% in RAM and serve over Unix Domain Socket.
	// Optional file export only runs if --out / --compact-out was explicitly passed on CLI.
	if outPath != "" && len(b) > 0 {
		writeAtomic(outPath, b)
	}
	if compactPath != "" && len(cb) > 0 {
		writeAtomic(compactPath, cb)
	}
}

func writeAtomic(path string, data []byte) {
	if err := cursor.WriteFileAtomic(path, data, 0o600, false); err != nil {
		log.Printf("writeAtomic %s failed: %v", path, err)
	}
}

func isAllowedLocalHost(hostHdr string) bool {
	if hostHdr == "" {
		return true
	}
	h := hostHdr
	if idx := strings.LastIndex(h, ":"); idx > 0 && !strings.HasSuffix(h, "]") {
		h = h[:idx]
	}
	h = strings.ToLower(strings.Trim(h, "[]"))
	return h == "127.0.0.1" || h == "localhost" || h == "::1"
}

func (s *Server) withAuthAndCORS(next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		// Prevent DNS rebinding attacks
		if !isAllowedLocalHost(r.Host) {
			http.Error(w, `{"error":"invalid_host"}`, http.StatusForbidden)
			return
		}
		// Strictly read-only HTTP methods
		if r.Method != http.MethodGet && r.Method != http.MethodOptions {
			w.Header().Set("Allow", "GET, OPTIONS")
			http.Error(w, `{"error":"method_not_allowed"}`, http.StatusMethodNotAllowed)
			return
		}
		w.Header().Set("X-Content-Type-Options", "nosniff")
		w.Header().Set("Cache-Control", "no-store")
		// CORS is OFF by default; only enabled when --cors-origin is explicitly configured
		if s.corsOrigin != "" {
			origin := r.Header.Get("Origin")
			if origin == s.corsOrigin {
				w.Header().Set("Access-Control-Allow-Origin", origin)
				w.Header().Set("Vary", "Origin")
				w.Header().Set("Access-Control-Allow-Headers", "X-Exporter-Token, Content-Type")
				w.Header().Set("Access-Control-Allow-Methods", "GET, OPTIONS")
			}
		}
		if r.Method == http.MethodOptions {
			w.WriteHeader(http.StatusNoContent)
			return
		}
		if s.authToken != "" && r.Header.Get("X-Exporter-Token") != s.authToken && r.URL.Query().Get("token") != s.authToken {
			http.Error(w, `{"error":"unauthorized"}`, http.StatusUnauthorized)
			return
		}
		next(w, r)
	}
}

func (s *Server) handleHealthz(w http.ResponseWriter, r *http.Request) {
	s.mu.RLock()
	h := s.summary.Host
	s.mu.RUnlock()
	perf := host.CollectExporterPerf()
	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(map[string]any{
		"ok":       true,
		"device":   h.DeviceLabel,
		"presence": h.Presence,
		"idle_sec": h.IdleSeconds,
		"rss_mb":   perf.RSSMB,
		"heap_mb":  perf.HeapAllocMB,
		"uptime_s": perf.UptimeSec,
	})
}

func writeJSONWithETag(w http.ResponseWriter, r *http.Request, etag string, body []byte) {
	if etag != "" {
		quoted := `"` + etag + `"`
		w.Header().Set("ETag", quoted)
		if r.Header.Get("If-None-Match") == quoted {
			w.WriteHeader(http.StatusNotModified)
			return
		}
	}
	w.Header().Set("Content-Type", "application/json")
	_, _ = w.Write(body)
}

func (s *Server) handleSummary(w http.ResponseWriter, r *http.Request) {
	wantHost := r.URL.Query().Get("host") == "1"
	if r.URL.Query().Get("refresh") == "1" || wantHost {
		now := time.Now()
		s.mu.Lock()
		canFast := now.Sub(s.lastManualRefresh) >= 2*time.Second
		canSlow := r.URL.Query().Get("refresh") == "1" && now.Sub(s.lastSlowRefresh) >= 20*time.Second
		if canFast {
			s.lastManualRefresh = now
		}
		if canSlow {
			s.lastSlowRefresh = now
		}
		s.mu.Unlock()
		if canFast {
			s.refreshAll(false, wantHost)
		}
		if canSlow {
			go s.refreshAll(true, false)
		}
	}
	s.mu.RLock()
	b := s.summaryBytes
	etag := s.summaryHash
	s.mu.RUnlock()
	writeJSONWithETag(w, r, etag, b)
}

func (s *Server) handleLive(w http.ResponseWriter, r *http.Request) {
	if r.URL.Query().Get("host") == "1" {
		s.refreshAll(false, true)
	}
	s.mu.RLock()
	b := s.liveBytes
	etag := s.liveHash
	s.mu.RUnlock()
	writeJSONWithETag(w, r, etag, b)
}

func (s *Server) handleDetail(w http.ResponseWriter, r *http.Request) {
	s.mu.RLock()
	b := s.detailBytes
	etag := s.detailHash
	s.mu.RUnlock()
	writeJSONWithETag(w, r, etag, b)
}

func (s *Server) handleExporterPerf(w http.ResponseWriter, r *http.Request) {
	s.mu.RLock()
	meta := s.summary.CollectorMeta
	s.mu.RUnlock()
	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(map[string]any{
		"perf":      host.CollectExporterPerf(),
		"collector": meta,
	})
}

func (s *Server) handleMetrics(w http.ResponseWriter, r *http.Request) {
	s.mu.RLock()
	sum := s.summary
	s.mu.RUnlock()
	perf := host.CollectExporterPerf()

	var sb strings.Builder
	sb.WriteString("# HELP muse_host_online Host online status (1=online)\n")
	sb.WriteString("# TYPE muse_host_online gauge\n")
	fmt.Fprintf(&sb, "muse_host_online{device=%q} 1\n", sum.Host.DeviceLabel)
	fmt.Fprintf(&sb, "muse_host_idle_seconds{device=%q} %d\n", sum.Host.DeviceLabel, sum.Host.IdleSeconds)
	fmt.Fprintf(&sb, "muse_host_cpu_cores{device=%q} %d\n", sum.Host.DeviceLabel, sum.Host.CPUCores)
	fmt.Fprintf(&sb, "muse_host_cpu_used_pct{device=%q} %.2f\n", sum.Host.DeviceLabel, sum.Host.CPUUsedPct)
	fmt.Fprintf(&sb, "muse_host_load1{device=%q} %.2f\n", sum.Host.DeviceLabel, sum.Host.Load1)
	fmt.Fprintf(&sb, "muse_host_mem_used_pct{device=%q} %.2f\n", sum.Host.DeviceLabel, sum.Host.MemUsedPct)
	fmt.Fprintf(&sb, "muse_host_disk_used_gb{device=%q} %.2f\n", sum.Host.DeviceLabel, sum.Host.DiskUsedGB)
	fmt.Fprintf(&sb, "muse_host_disk_free_gb{device=%q} %.2f\n", sum.Host.DeviceLabel, sum.Host.DiskFreeGB)
	fmt.Fprintf(&sb, "muse_host_disk_total_gb{device=%q} %.2f\n", sum.Host.DeviceLabel, sum.Host.DiskTotalGB)
	fmt.Fprintf(&sb, "muse_host_disk_used_pct{device=%q} %.2f\n", sum.Host.DeviceLabel, sum.Host.DiskUsedPct)
	fmt.Fprintf(&sb, "muse_host_net_rx_kbps{device=%q} %.2f\n", sum.Host.DeviceLabel, sum.Host.NetRxKBps)
	fmt.Fprintf(&sb, "muse_host_net_tx_kbps{device=%q} %.2f\n", sum.Host.DeviceLabel, sum.Host.NetTxKBps)
	if sum.Cost != nil {
		fmt.Fprintf(&sb, "muse_ai_cost_today_usd{device=%q} %.2f\n", sum.Host.DeviceLabel, sum.Cost.TodayUSD)
		fmt.Fprintf(&sb, "muse_ai_cache_saved_today_usd{device=%q} %.2f\n", sum.Host.DeviceLabel, sum.Cost.TodayCacheSavedUSD)
	}
	if sum.Host.BatteryPct >= 0 {
		fmt.Fprintf(&sb, "muse_host_battery_pct{device=%q} %d\n", sum.Host.DeviceLabel, sum.Host.BatteryPct)
	}
	fmt.Fprintf(&sb, "muse_exporter_rss_mb{device=%q} %.2f\n", sum.Host.DeviceLabel, perf.RSSMB)
	fmt.Fprintf(&sb, "muse_exporter_heap_alloc_mb{device=%q} %.2f\n", sum.Host.DeviceLabel, perf.HeapAllocMB)
	fmt.Fprintf(&sb, "muse_exporter_last_scan_ms{device=%q} %d\n", sum.Host.DeviceLabel, sum.CollectorMeta.LastScanMs)
	for tool, b := range sum.ByTool {
		fmt.Fprintf(&sb, "muse_tokens_total{device=%q,tool=%q,kind=\"input\"} %d\n", sum.Host.DeviceLabel, tool, b.Input)
		fmt.Fprintf(&sb, "muse_tokens_total{device=%q,tool=%q,kind=\"output\"} %d\n", sum.Host.DeviceLabel, tool, b.Output)
		fmt.Fprintf(&sb, "muse_tokens_total{device=%q,tool=%q,kind=\"cache_read\"} %d\n", sum.Host.DeviceLabel, tool, b.CacheRead)
		fmt.Fprintf(&sb, "muse_tokens_total{device=%q,tool=%q,kind=\"cache_write\"} %d\n", sum.Host.DeviceLabel, tool, b.CacheWrite)
	}
	if sum.Network != nil {
		for _, n := range sum.Network.Nodes {
			okVal := 0
			if n.OK {
				okVal = 1
			}
			fmt.Fprintf(&sb, "muse_surge_node_ok{device=%q,group=%q,node=%q} %d\n", sum.Host.DeviceLabel, n.Group, n.Name, okVal)
			if n.OK {
				fmt.Fprintf(&sb, "muse_surge_node_rtt_ms{device=%q,group=%q,node=%q} %d\n", sum.Host.DeviceLabel, n.Group, n.Name, n.RTTMs)
			}
		}
	}
	w.Header().Set("Content-Type", "text/plain; version=0.0.4; charset=utf-8")
	_, _ = w.Write([]byte(sb.String()))
}

func main() {
	// Dispatch read-only CLI subcommands (`status`, `doctor`, `help`) before starting daemon flags.
	if len(os.Args) > 1 && !strings.HasPrefix(os.Args[1], "-") {
		if runSubcommand(os.Args[1]) {
			return
		}
	}

	// Ultra-low memory, minimal OS threads, zero idle-wakeup tuning
	runtime.GOMAXPROCS(1)
	debug.SetGCPercent(40)
	debug.SetMemoryLimit(12 << 20) // 12 MiB soft cap

	listen := flag.String("listen", "127.0.0.1:9199", "HTTP listen address")
	tlsListen := flag.String("tls-listen", "", "Optional HTTPS listen address (e.g. 127.0.0.1:9443)")
	tlsCert := flag.String("tls-cert", "", "Path to TLS certificate PEM")
	tlsKey := flag.String("tls-key", "", "Path to TLS private key PEM")
	device := flag.String("device", "", "Human-readable device label (auto-detected if empty)")
	interval := flag.Duration("interval", 60*time.Second, "Incremental token scan interval")
	once := flag.Bool("once", false, "Run one scan, print JSON summary and exit")
	stateFile := flag.String("state", "", "Path to incremental cursor state file")
	outFile := flag.String("out", "", "Optional path to atomically write latest summary JSON for local readers (Muse/Hana)")
	compactFile := flag.String("compact-out", "", "Optional path to atomically write ultra-compact (~1.8KB) JSON for Muse")
	corsOrigin := flag.String("cors-origin", "", "Optional explicit CORS origin allowlist (default: CORS disabled)")
	privacyMode := flag.String("privacy", "personal", "Privacy mode: personal (scrub secrets/tokens/paths) or strict (also mask emails/accounts)")
	tzFlag := flag.String("tz", "", "Optional fixed IANA timezone for daily bucketing (e.g. Asia/Shanghai); persisted in state.json")
	token := flag.String("token", os.Getenv("MUSE_EXPORTER_TOKEN"), "Optional static auth token")
	flag.Parse()

	home, err := os.UserHomeDir()
	if err != nil {
		log.Fatalf("cannot determine home dir: %v", err)
	}
	stPath := *stateFile
	if stPath == "" {
		stPath = filepath.Join(home, ".cache", "pulsebar", "state.json")
		// One-time seamless migration from legacy ~/.cache/mac-muse-exporter/state.json (zero token history lost)
		if _, err := os.Stat(stPath); os.IsNotExist(err) {
			legacy := filepath.Join(home, ".cache", "mac-muse-exporter", "state.json")
			if data, err := os.ReadFile(legacy); err == nil {
				_ = os.MkdirAll(filepath.Dir(stPath), 0o700)
				_ = os.WriteFile(stPath, data, 0o600)
			}
		}
	}
	cacheDir := filepath.Dir(stPath)
	_ = os.MkdirAll(cacheDir, 0o700)
	outPath := strings.TrimSpace(*outFile)
	// Remove legacy periodic disk snapshot files so ~/.cache/pulsebar stays zero-churn!
	if outPath == "" {
		for _, legacySnap := range []string{"live.json", "detail.json", "latest-summary.json"} {
			_ = os.Remove(filepath.Join(cacheDir, legacySnap))
		}
	}
	devLabel := strings.TrimSpace(*device)
	if devLabel == "" {
		userName := strings.TrimSpace(os.Getenv("USER"))
		modelName := detectMarketingModelSysctl()
		switch {
		case userName != "" && modelName != "":
			devLabel = userName + "'s " + modelName
		case modelName != "":
			devLabel = modelName
		default:
			devLabel = "Mac"
		}
	}

	var instLock *cursor.InstanceLock
	if !*once {
		instLock, err = cursor.AcquireInstanceLock(filepath.Join(cacheDir, "exporter.lock"))
		if err != nil {
			log.Fatalf("single-instance lock failed: %v", err)
		}
		defer instLock.Release()
	}

	eng, err := collector.NewEngine(home, stPath)
	if err != nil {
		log.Fatalf("init engine: %v", err)
	}
	tzChoice := *tzFlag
	if tzChoice == "" {
		tzChoice = eng.State.Timezone
	}
	if tzChoice == "" {
		tzChoice = "Asia/Shanghai"
	}
	eng.State.Timezone = collector.SetTimezone(tzChoice)

	kw, kwErr := watcher.New(3 * time.Second)
	if kwErr != nil {
		log.Printf("kqueue watcher unavailable (falling back to ticker): %v", kwErr)
	}
	srv := &Server{
		engine:        eng,
		kw:            kw,
		deviceLabel:   devLabel,
		authToken:     *token,
		corsOrigin:    *corsOrigin,
		strictPrivacy: strings.EqualFold(*privacyMode, "strict"),
		outPath:       outPath,
		compactPath:   *compactFile,
	}
	srv.refreshAll(true, *once)

	if *once {
		if kw != nil {
			kw.Close()
		}
		fmt.Println(string(srv.summaryBytes))
		return
	}

	ctx, cancel := context.WithCancel(context.Background())
	if kw != nil {
		go kw.Run(ctx, func(changedPaths []string) {
			srv.refreshAll(false, false, changedPaths...)
		})
	}

	// Zero-subprocess background loop: no 60s ps/vm_stat/ioreg polling!
	// Only runs a lazy 5-minute fallback incremental token & quota check (10m on battery).
	_ = interval
	go func() {
		slowTicker := time.NewTicker(5 * time.Minute)
		defer slowTicker.Stop()
		slowTickCount := 0
		for {
			select {
			case <-ctx.Done():
				return
			case <-slowTicker.C:
				slowTickCount++
				if host.IsOnBattery() && slowTickCount%2 == 1 {
					srv.refreshAll(false, false)
					continue
				}
				srv.refreshAll(true, false)
			}
		}
	}()

	mux := http.NewServeMux()
	mux.HandleFunc("/healthz", srv.withAuthAndCORS(srv.handleHealthz))
	mux.HandleFunc("/api/v1/summary", srv.withAuthAndCORS(srv.handleSummary))
	mux.HandleFunc("/api/v1/live", srv.withAuthAndCORS(srv.handleLive))
	mux.HandleFunc("/api/v1/detail", srv.withAuthAndCORS(srv.handleDetail))
	mux.HandleFunc("/api/v1/exporter", srv.withAuthAndCORS(srv.handleExporterPerf))
	mux.HandleFunc("/metrics", srv.withAuthAndCORS(srv.handleMetrics))

	// Primary zero-overhead local IPC: Unix Domain Socket (~/.cache/pulsebar/pulsebar.sock, 0600)
	sockPath := filepath.Join(cacheDir, "pulsebar.sock")
	_ = os.Remove(sockPath)
	var unixLn net.Listener
	if ln, err := net.Listen("unix", sockPath); err == nil {
		_ = os.Chmod(sockPath, 0o600)
		unixLn = ln
		unixSrv := &http.Server{
			Handler:           mux,
			ReadHeaderTimeout: 3 * time.Second,
			WriteTimeout:      5 * time.Second,
			IdleTimeout:       30 * time.Second,
		}
		go func() {
			if err := unixSrv.Serve(ln); err != nil && err != http.ErrServerClosed {
				log.Printf("unix socket server error: %v", err)
			}
		}()
	}

	httpSrv := &http.Server{
		Addr:              *listen,
		Handler:           mux,
		ReadHeaderTimeout: 3 * time.Second,
		WriteTimeout:      5 * time.Second,
		IdleTimeout:       30 * time.Second,
	}

	var httpsSrv *http.Server
	if *tlsListen != "" && *tlsCert != "" && *tlsKey != "" {
		httpsSrv = &http.Server{
			Addr:              *tlsListen,
			Handler:           mux,
			ReadHeaderTimeout: 3 * time.Second,
			WriteTimeout:      5 * time.Second,
			IdleTimeout:       30 * time.Second,
		}
		go func() {
			log.Printf("pulsebar HTTPS listening on https://%s", *tlsListen)
			if err := httpsSrv.ListenAndServeTLS(*tlsCert, *tlsKey); err != nil && err != http.ErrServerClosed {
				log.Printf("https server error: %v", err)
			}
		}()
	}

	go func() {
		sig := make(chan os.Signal, 1)
		signal.Notify(sig, syscall.SIGINT, syscall.SIGTERM)
		<-sig
		cancel()
		if kw != nil {
			kw.Close()
		}
		_ = eng.State.Save(stPath)
		if unixLn != nil {
			_ = unixLn.Close()
		}
		_ = os.Remove(sockPath)
		_ = httpSrv.Close()
		if httpsSrv != nil {
			_ = httpsSrv.Close()
		}
	}()

	log.Printf("pulsebar listening on unix://%s + http://%s (state=%s)", sockPath, *listen, stPath)
	if err := httpSrv.ListenAndServe(); err != nil && err != http.ErrServerClosed {
		log.Fatalf("http server: %v", err)
	}
}

func detectMarketingModelSysctl() string {
	hw, err := syscall.Sysctl("hw.model")
	if err != nil || hw == "" {
		return "Mac"
	}
	prefixes := []struct {
		prefix string
		label  string
	}{
		{"MacBookPro", "MacBook Pro"},
		{"MacBookAir", "MacBook Air"},
		{"MacBook", "MacBook"},
		{"Macmini", "Mac mini"},
		{"MacStudio", "Mac Studio"},
		{"MacPro", "Mac Pro"},
		{"iMacPro", "iMac Pro"},
		{"iMac", "iMac"},
	}
	for _, p := range prefixes {
		if strings.HasPrefix(hw, p.prefix) {
			return p.label
		}
	}
	return "Mac"
}
