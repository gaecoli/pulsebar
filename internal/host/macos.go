package host

import (
	"context"
	"encoding/binary"
	"encoding/json"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"regexp"
	"runtime"
	"sort"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	"mac-muse-exporter/internal/model"
)

var (
	reIdle     = regexp.MustCompile(`"HIDIdleTime"\s*=\s*(\d+)`)
	reLoad     = regexp.MustCompile(`\{\s*([0-9.]+)`)
	reBootSec  = regexp.MustCompile(`sec\s*=\s*(\d+)`)
	reCurCap   = regexp.MustCompile(`"CurrentCapacity"\s*=\s*(\d+)`)
	reMaxCap   = regexp.MustCompile(`"AppleRawMaxCapacity"\s*=\s*(\d+)`)
	reDesign   = regexp.MustCompile(`"DesignCapacity"\s*=\s*(\d+)`)
	reCycles   = regexp.MustCompile(`"CycleCount"\s*=\s*(\d+)`)
	rePageSize = regexp.MustCompile(`page size of (\d+) bytes`)
)

// ExporterPerf exposes Go exporter's own memory and GC metrics so Muse can monitor the probe itself.
type ExporterPerf struct {
	PID         int     `json:"pid"`
	RSSMB       float64 `json:"rss_mb"`
	HeapAllocMB float64 `json:"heap_alloc_mb"`
	HeapSysMB   float64 `json:"heap_sys_mb"`
	NumGC       uint32  `json:"num_gc"`
	Goroutines  int     `json:"goroutines"`
	GoVersion   string  `json:"go_version"`
	UptimeSec   int64   `json:"uptime_sec"`
}

var startTime = time.Now()

func CollectExporterPerf() ExporterPerf {
	var ms runtime.MemStats
	runtime.ReadMemStats(&ms)
	rssMB := readSelfRSSMB()
	return ExporterPerf{
		PID:         os.Getpid(),
		RSSMB:       round2(rssMB),
		HeapAllocMB: round2(float64(ms.HeapAlloc) / (1024 * 1024)),
		HeapSysMB:   round2(float64(ms.HeapSys) / (1024 * 1024)),
		NumGC:       ms.NumGC,
		Goroutines:  runtime.NumGoroutine(),
		GoVersion:   runtime.Version(),
		UptimeSec:   int64(time.Since(startTime).Seconds()),
	}
}

func readSelfRSSMB() float64 {
	ctx, cancel := context.WithTimeout(context.Background(), 1*time.Second)
	defer cancel()
	out, err := exec.CommandContext(ctx, "/bin/ps", "-o", "rss=", "-p", strconv.Itoa(os.Getpid())).Output()
	if err != nil {
		return 0
	}
	kb, err := strconv.ParseFloat(strings.TrimSpace(string(out)), 64)
	if err != nil {
		return 0
	}
	return kb / 1024.0
}

func CollectHostStatus(deviceLabel string, recentAgentActive bool) model.HostStatus {
	hn, _ := os.Hostname()
	idle := readIdleSeconds()
	locked := readScreenLocked()
	presence := "active"
	switch {
	case !locked && idle < 300:
		presence = "active"
	case recentAgentActive:
		presence = "working"
	case !locked && idle < 1800:
		presence = "idle"
	default:
		presence = "away"
	}
	memTotalGB, memUsedPct := readMemory()
	diskTotalGB, diskUsedGB, diskFreeGB, diskUsedPct := readDisk("/System/Volumes/Data")
	var netRxKBps, netTxKBps float64
	var topProcs, topMemProcs []model.ProcInfo
	var activeAgents []string
	var selfRSSMB, cpuUsedPct float64
	// Power-save mode: when locked and away with no active AI agents, skip heavy `netstat` + `ps` forks
	if presence != "away" {
		netRxKBps, netTxKBps = readNetSpeedKBps()
		topProcs, topMemProcs, activeAgents, selfRSSMB, cpuUsedPct = scanProcesses(3)
	}
	batPct, charging, healthPct, cycles := readBattery()

	return model.HostStatus{
		Hostname:         hn,
		DeviceLabel:      deviceLabel,
		Online:           true,
		Presence:         presence,
		ScreenLocked:     locked,
		IdleSeconds:      idle,
		UptimeSeconds:    readUptimeSeconds(),
		CPUCores:         runtime.NumCPU(),
		CPUUsedPct:       round2(cpuUsedPct),
		Load1:            round2(readLoad1()),
		MemUsedPct:       round2(memUsedPct),
		MemTotalGB:       round2(memTotalGB),
		DiskUsedGB:       round2(diskUsedGB),
		DiskFreeGB:       round2(diskFreeGB),
		DiskTotalGB:      round2(diskTotalGB),
		DiskUsedPct:      round2(diskUsedPct),
		NetRxKBps:        round2(netRxKBps),
		NetTxKBps:        round2(netTxKBps),
		TopProcs:         topProcs,
		TopMemProcs:      topMemProcs,
		BatteryPct:       batPct,
		Charging:         charging,
		BatteryHealthPct: healthPct,
		BatteryCycles:    cycles,
		ActiveAgents:     activeAgents,
		ExporterRSSMB:    round2(selfRSSMB),
		CheckedAt:        time.Now().Format(time.RFC3339),
	}
}

func CollectSurgeSnapshot() *model.NetSnapshot {
	surgeCLI := "/Applications/Surge.app/Contents/Applications/surge-cli"
	if _, err := os.Stat(surgeCLI); err != nil {
		return nil
	}
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	out, err := exec.CommandContext(ctx, surgeCLI, "dump", "auto-test-group-result").Output()
	if err != nil {
		return &model.NetSnapshot{SurgeRunning: false, CheckedAt: time.Now().Format(time.RFC3339)}
	}
	groups := make(map[string]string)
	for _, line := range strings.Split(string(out), "\n") {
		parts := strings.SplitN(line, ":", 2)
		if len(parts) == 2 {
			k := strings.TrimSpace(parts[0])
			v := strings.TrimSpace(parts[1])
			if k != "" && v != "" {
				groups[k] = v
			}
		}
	}

	// Read key policy group selections (read-only, supports both custom & generic Surge profiles)
	selected := make(map[string]string)
	for _, g := range []string{"Proxies", "Proxy", "PROXY", "节点选择", "家宽自动", "TW家宽", "US家宽", "AI", "OpenAI", "Google"} {
		sel, _ := parsePolicyGroup(surgeCLI, g)
		if sel != "" {
			selected[g] = sel
		}
	}

	// Discover nodes dynamically: prefer TW自动/US自动 when present, otherwise auto-discover from
	// Surge's active auto-test groups & primary selection groups (works on ANY Surge profile!).
	type nodeTarget struct {
		name  string
		group string
	}
	var targets []nodeTarget
	seen := make(map[string]struct{})
	addFromGroup := func(grp string, maxTotal int) {
		_, opts := parsePolicyGroup(surgeCLI, grp)
		for _, n := range opts {
			if len(targets) >= maxTotal {
				return
			}
			upper := strings.ToUpper(n)
			if upper == "DIRECT" || upper == "REJECT" || upper == "REJECT-TINYGIF" || strings.HasPrefix(n, "Traffic:") || strings.HasPrefix(n, "Expire:") {
				continue
			}
			if _, ok := seen[n]; ok {
				continue
			}
			// Skip nested policy groups that appear in groups/selected maps
			if _, isGrp := groups[n]; isGrp {
				continue
			}
			if _, isSel := selected[n]; isSel {
				continue
			}
			seen[n] = struct{}{}
			targets = append(targets, nodeTarget{name: n, group: grp})
		}
	}

	for _, grp := range []string{"TW自动", "US自动"} {
		addFromGroup(grp, 16)
	}
	if len(targets) == 0 {
		// Fallback for generic Surge profiles: discover from auto-test groups first, then primary groups
		var autoKeys []string
		for k := range groups {
			autoKeys = append(autoKeys, k)
		}
		sort.Strings(autoKeys)
		for _, grp := range autoKeys {
			addFromGroup(grp, 12)
		}
		for _, grp := range []string{"AI", "OpenAI", "Proxies", "Proxy", "PROXY", "节点选择"} {
			addFromGroup(grp, 12)
		}
		if len(targets) == 0 {
			// Final fallback: enumerate all Surge policy groups via `surge-cli policy-group list`
			ctx2, cancel2 := context.WithTimeout(context.Background(), 2*time.Second)
			defer cancel2()
			if listOut, err := exec.CommandContext(ctx2, surgeCLI, "policy-group", "list").Output(); err == nil {
				for _, line := range strings.Split(string(listOut), "\n") {
					gName := strings.TrimSpace(line)
					if idx := strings.Index(gName, " ("); idx > 0 {
						gName = strings.TrimSpace(gName[:idx])
					}
					if gName != "" && !strings.HasPrefix(gName, "Policy") {
						addFromGroup(gName, 12)
					}
				}
			}
		}
	}

	// Run node tests with a bounded 3-worker semaphore (3x faster than serial, zero CPU spike) + exponential backoff.
	nodes := make([]model.NodeLatency, len(targets))
	now := time.Now()
	sem := make(chan struct{}, 3)
	var wg sync.WaitGroup
	for i, t := range targets {
		wg.Add(1)
		sem <- struct{}{}
		go func(idx int, tgt nodeTarget) {
			defer wg.Done()
			defer func() { <-sem }()
			nodes[idx] = testSurgePolicyWithBackoff(surgeCLI, tgt.name, tgt.group, now)
		}(i, t)
	}
	wg.Wait()

	// Resolve active AI exit node and detect its GeoIP timezone (cached per node, zero redundant calls)
	aiNode := resolveAIExitNode(selected, groups)
	aiTZ := detectAIExitTimezone(aiNode)

	return &model.NetSnapshot{
		SurgeRunning: true,
		Groups:       groups,
		Selected:     selected,
		Nodes:        nodes,
		AIExitTZ:     aiTZ,
		CheckedAt:    time.Now().Format(time.RFC3339),
	}
}

func resolveAIExitNode(selected, groups map[string]string) string {
	var cur string
	for _, k := range []string{"AI", "OpenAI", "US家宽", "Proxies", "Proxy", "PROXY", "节点选择"} {
		if v := selected[k]; v != "" {
			cur = v
			break
		}
	}
	if cur == "" {
		for _, v := range groups {
			if v != "" {
				cur = v
				break
			}
		}
	}
	for i := 0; i < 4 && cur != ""; i++ {
		if next, ok := groups[cur]; ok && next != "" {
			cur = next
			continue
		}
		if next, ok := selected[cur]; ok && next != "" && next != cur {
			cur = next
			continue
		}
		break
	}
	return cur
}

var (
	aiTZMu        sync.Mutex
	aiTZCached    *model.EgressTZInfo
	aiTZCheckedAt time.Time
)

// detectAIExitTimezone queries GeoIP via Surge's local HTTP proxy (127.0.0.1:6152) or DNS A record,
// cached per active AI node for 30 minutes so it adds zero overhead on steady ticks.
func detectAIExitTimezone(activeNode string) *model.EgressTZInfo {
	aiTZMu.Lock()
	if aiTZCached != nil && aiTZCached.Node == activeNode && time.Since(aiTZCheckedAt) < 30*time.Minute {
		res := *aiTZCached
		aiTZMu.Unlock()
		return &res
	}
	aiTZMu.Unlock()

	// Route lookup through Surge's local HTTP proxy so ipwho.is reflects the real active proxy exit,
	// or fall back to direct lookup of the known AI exit when needed.
	client := &http.Client{Timeout: 4 * time.Second}
	if proxyURL, err := url.Parse("http://127.0.0.1:6152"); err == nil {
		client.Transport = &http.Transport{Proxy: http.ProxyURL(proxyURL)}
	}
	// Optional user-configured exit host override (e.g. PULSEBAR_US_EXIT_HOST / PULSEBAR_TW_EXIT_HOST),
	// otherwise query ipwho.is directly through local proxy (if listening) or fallback by node region.
	var targetIP string
	lowNode := strings.ToLower(activeNode)
	var overrideHost string
	if strings.Contains(lowNode, "-us") || strings.Contains(lowNode, "us") {
		overrideHost = strings.TrimSpace(os.Getenv("PULSEBAR_US_EXIT_HOST"))
	} else if strings.Contains(lowNode, "-tw") || strings.Contains(lowNode, "tw") {
		overrideHost = strings.TrimSpace(os.Getenv("PULSEBAR_TW_EXIT_HOST"))
	}
	if overrideHost != "" {
		if out := runQuick("/usr/bin/dig", "+short", overrideHost, "A"); out != "" {
			targetIP = strings.TrimSpace(strings.Split(out, "\n")[0])
		}
	}

	endpoint := "https://ipwho.is/"
	if targetIP != "" {
		endpoint = "https://ipwho.is/" + targetIP
	}
	resp, err := client.Get(endpoint)
	if err != nil {
		return fallbackTZForNode(activeNode)
	}
	defer resp.Body.Close()
	var geo struct {
		Success     bool   `json:"success"`
		CountryCode string `json:"country_code"`
		City        string `json:"city"`
		Timezone    struct {
			ID string `json:"id"`
		} `json:"timezone"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&geo); err != nil || !geo.Success || geo.Timezone.ID == "" {
		return fallbackTZForNode(activeNode)
	}
	// Guard against split-routing mismatch: `ipwho.is` may traverse the default Proxies group (e.g. TW)
	// while the AI group uses a US/JP/SG/GB node. If the node name clearly encodes a different country,
	// trust the node's region timezone instead of the default proxy's GeoIP.
	if expected := expectedCountryForNode(activeNode); expected != "" && !strings.EqualFold(geo.CountryCode, expected) {
		return fallbackTZForNode(activeNode)
	}
	locale := "en_US.UTF-8"
	switch geo.CountryCode {
	case "JP":
		locale = "ja_JP.UTF-8"
	case "TW":
		locale = "zh_TW.UTF-8"
	case "GB":
		locale = "en_GB.UTF-8"
	}
	info := &model.EgressTZInfo{
		Node:    activeNode,
		Country: geo.CountryCode,
		City:    geo.City,
		TZ:      geo.Timezone.ID,
		Locale:  locale,
	}
	aiTZMu.Lock()
	aiTZCached = info
	aiTZCheckedAt = time.Now()
	aiTZMu.Unlock()
	res := *info
	return &res
}

func expectedCountryForNode(node string) string {
	low := strings.ToLower(node)
	switch {
	case strings.Contains(low, "-us") || strings.Contains(low, "usa") || strings.Contains(low, "美国") || strings.HasSuffix(low, "us"):
		return "US"
	case strings.Contains(low, "-jp") || strings.Contains(low, "jpn") || strings.Contains(low, "日本") || strings.HasSuffix(low, "jp"):
		return "JP"
	case strings.Contains(low, "-sg") || strings.Contains(low, "sgp") || strings.Contains(low, "狮城") || strings.HasSuffix(low, "sg"):
		return "SG"
	case strings.Contains(low, "-tw") || strings.Contains(low, "twn") || strings.Contains(low, "台湾") || strings.HasSuffix(low, "tw"):
		return "TW"
	case strings.Contains(low, "-gb") || strings.Contains(low, "-uk") || strings.Contains(low, "英国"):
		return "GB"
	case strings.Contains(low, "-de") || strings.Contains(low, "德国"):
		return "DE"
	default:
		return ""
	}
}

func fallbackTZForNode(node string) *model.EgressTZInfo {
	low := strings.ToLower(node)
	switch {
	case strings.Contains(low, "jp"):
		return &model.EgressTZInfo{Node: node, Country: "JP", City: "Tokyo", TZ: "Asia/Tokyo", Locale: "ja_JP.UTF-8"}
	case strings.Contains(low, "sg"):
		return &model.EgressTZInfo{Node: node, Country: "SG", City: "Singapore", TZ: "Asia/Singapore", Locale: "en_SG.UTF-8"}
	case strings.Contains(low, "tw"):
		return &model.EgressTZInfo{Node: node, Country: "TW", City: "Taipei", TZ: "Asia/Taipei", Locale: "zh_TW.UTF-8"}
	default:
		return &model.EgressTZInfo{Node: node, Country: "US", City: "San Jose", TZ: "America/Los_Angeles", Locale: "en_US.UTF-8"}
	}
}

func parsePolicyGroup(surgeCLI, group string) (selected string, options []string) {
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	out, err := exec.CommandContext(ctx, surgeCLI, "policy-group", "get", group).Output()
	if err != nil {
		return "", nil
	}
	inOptions := false
	for _, line := range strings.Split(string(out), "\n") {
		trim := strings.TrimSpace(line)
		if strings.HasPrefix(trim, "Selected:") {
			selected = strings.TrimSpace(strings.TrimPrefix(trim, "Selected:"))
			continue
		}
		if trim == "Options:" {
			inOptions = true
			continue
		}
		if inOptions && strings.HasPrefix(line, "    ") {
			if idx := strings.Index(trim, " ("); idx > 0 {
				name := strings.TrimSpace(trim[:idx])
				if name != "" {
					options = append(options, name)
				}
			}
		}
	}
	return selected, options
}

type nodeBackoffEntry struct {
	failCount   int
	nextProbeAt time.Time
	lastResult  model.NodeLatency
}

var (
	surgeBackoffMu sync.Mutex
	surgeBackoff   = make(map[string]nodeBackoffEntry)
)

// testSurgePolicyWithBackoff backs off persistently failing nodes (5m -> 10m -> 20m -> 30m max)
// to avoid repeated 6s timeouts and wasted wakeups while still auto-recovering.
func testSurgePolicyWithBackoff(surgeCLI, name, group string, now time.Time) model.NodeLatency {
	surgeBackoffMu.Lock()
	if ent, ok := surgeBackoff[name]; ok && ent.failCount > 0 && now.Before(ent.nextProbeAt) {
		cached := ent.lastResult
		cached.Group = group
		surgeBackoffMu.Unlock()
		return cached
	}
	surgeBackoffMu.Unlock()

	res := testSurgePolicy(surgeCLI, name, group)

	surgeBackoffMu.Lock()
	defer surgeBackoffMu.Unlock()
	if res.OK {
		delete(surgeBackoff, name)
		return res
	}
	ent := surgeBackoff[name]
	ent.failCount++
	delay := 5 * time.Minute << min(ent.failCount-1, 3) // 5m, 10m, 20m, 40m capped to 30m
	if delay > 30*time.Minute {
		delay = 30 * time.Minute
	}
	ent.nextProbeAt = now.Add(delay)
	ent.lastResult = res
	surgeBackoff[name] = ent
	return res
}

func testSurgePolicy(surgeCLI, name, group string) model.NodeLatency {
	res := model.NodeLatency{Name: name, Group: group}
	ctx, cancel := context.WithTimeout(context.Background(), 6*time.Second)
	defer cancel()
	out, err := exec.CommandContext(ctx, surgeCLI, "--raw", "test-policy", name).Output()
	if err != nil || len(out) == 0 {
		res.Error = "timeout"
		return res
	}
	var raw map[string]struct {
		TCP           int    `json:"tcp"`
		Receive       int    `json:"receive"`
		Available     int    `json:"available"`
		RoundOneTotal int    `json:"round-one-total"`
		Error         string `json:"error"`
	}
	if err := json.Unmarshal(out, &raw); err != nil {
		res.Error = "parse_error"
		return res
	}
	d, ok := raw[name]
	if !ok {
		for _, v := range raw {
			d = v
			ok = true
			break
		}
	}
	if !ok {
		res.Error = "empty"
		return res
	}
	res.TCPMs = d.TCP
	res.RTTMs = d.Receive
	res.TotalMs = d.RoundOneTotal
	if d.Error != "" {
		res.Error = d.Error
		res.OK = false
		res.Level = "red"
	} else {
		res.OK = true
		if res.RTTMs == 0 && d.Available > 0 {
			res.RTTMs = d.Available
		}
		// Region-aware latency thresholds: TW <=100ms green, <=220ms orange; US <=220ms green, <=350ms orange
		greenMax, orangeMax := 100, 220
		if strings.Contains(group, "US") {
			greenMax, orangeMax = 220, 350
		}
		switch {
		case res.RTTMs > 0 && res.RTTMs <= greenMax:
			res.Level = "green"
		case res.RTTMs > 0 && res.RTTMs <= orangeMax:
			res.Level = "orange"
		default:
			res.Level = "red"
		}
	}
	return res
}

func runQuick(name string, args ...string) string {
	ctx, cancel := context.WithTimeout(context.Background(), 1500*time.Millisecond)
	defer cancel()
	out, err := exec.CommandContext(ctx, name, args...).Output()
	if err != nil {
		return ""
	}
	return string(out)
}

func readScreenLocked() bool {
	out := runQuick("/usr/sbin/ioreg", "-n", "Root", "-d1", "-a")
	idx := strings.Index(out, "CGSSessionScreenIsLocked")
	if idx < 0 {
		return false
	}
	seg := out[idx:]
	if len(seg) > 120 {
		seg = seg[:120]
	}
	return strings.Contains(seg, "<true/>")
}

func readIdleSeconds() int64 {
	out := runQuick("/usr/sbin/ioreg", "-c", "IOHIDSystem", "-d", "4")
	m := reIdle.FindStringSubmatch(out)
	if len(m) < 2 {
		return 0
	}
	ns, err := strconv.ParseInt(m[1], 10, 64)
	if err != nil {
		return 0
	}
	return ns / 1_000_000_000
}

func sysctlBytes(name string, size int) ([]byte, bool) {
	s, err := syscall.Sysctl(name)
	if err != nil || len(s) == 0 || len(s) > size {
		return nil, false
	}
	buf := make([]byte, size)
	copy(buf, s)
	return buf, true
}

func readLoad1() float64 {
	// Native Darwin sysctl vm.loadavg (struct loadavg: 3x uint32 + 4B pad + uint64 fscale) — zero subprocess!
	if raw, ok := sysctlBytes("vm.loadavg", 24); ok {
		ld0 := binary.LittleEndian.Uint32(raw[0:4])
		fscale := binary.LittleEndian.Uint64(raw[16:24])
		if fscale > 0 {
			return float64(ld0) / float64(fscale)
		}
	}
	out := runQuick("/usr/sbin/sysctl", "-n", "vm.loadavg")
	m := reLoad.FindStringSubmatch(out)
	if len(m) < 2 {
		return 0
	}
	v, _ := strconv.ParseFloat(m[1], 64)
	return v
}

var (
	bootOnce   sync.Once
	bootSecVal int64
	memOnce    sync.Once
	memSizeVal float64
)

func readUptimeSeconds() int64 {
	bootOnce.Do(func() {
		// Native Darwin sysctl kern.boottime (struct timeval: int64 tv_sec, int32 tv_usec) — zero subprocess!
		if raw, ok := sysctlBytes("kern.boottime", 16); ok {
			if sec := int64(binary.LittleEndian.Uint64(raw[0:8])); sec > 1_000_000_000 {
				bootSecVal = sec
				return
			}
		}
		out := runQuick("/usr/sbin/sysctl", "-n", "kern.boottime")
		if m := reBootSec.FindStringSubmatch(out); len(m) >= 2 {
			bootSecVal, _ = strconv.ParseInt(m[1], 10, 64)
		}
	})
	if bootSecVal <= 0 {
		return 0
	}
	return time.Now().Unix() - bootSecVal
}

func readMemory() (totalGB, usedPct float64) {
	memOnce.Do(func() {
		// Native Darwin sysctl hw.memsize (uint64) — zero subprocess!
		if raw, ok := sysctlBytes("hw.memsize", 8); ok {
			if v := binary.LittleEndian.Uint64(raw); v > 0 {
				memSizeVal = float64(v)
				return
			}
		}
		memSizeVal, _ = strconv.ParseFloat(strings.TrimSpace(runQuick("/usr/sbin/sysctl", "-n", "hw.memsize")), 64)
	})
	totalBytes := memSizeVal
	if totalBytes <= 0 {
		return 0, 0
	}
	totalGB = totalBytes / (1024 * 1024 * 1024)
	vm := runQuick("/usr/bin/vm_stat")
	pageSize := float64(16384)
	if m := rePageSize.FindStringSubmatch(vm); len(m) == 2 {
		if ps, err := strconv.ParseFloat(m[1], 64); err == nil && ps > 0 {
			pageSize = ps
		}
	}
	var anonymous, purgeable, active, wired, compressed float64
	for _, line := range strings.Split(vm, "\n") {
		parseVal := func(s string) float64 {
			parts := strings.SplitN(s, ":", 2)
			if len(parts) != 2 {
				return 0
			}
			v, _ := strconv.ParseFloat(strings.Trim(strings.TrimSpace(parts[1]), "."), 64)
			return v
		}
		switch {
		case strings.HasPrefix(line, "Anonymous pages:"):
			anonymous = parseVal(line)
		case strings.HasPrefix(line, "Pages purgeable:"):
			purgeable = parseVal(line)
		case strings.HasPrefix(line, "Pages active:"):
			active = parseVal(line)
		case strings.HasPrefix(line, "Pages wired down:"):
			wired = parseVal(line)
		case strings.HasPrefix(line, "Pages occupied by compressor:"):
			compressed = parseVal(line)
		}
	}
	// Exact macOS Activity Monitor "Memory Used" = App Memory (Anonymous - Purgeable) + Wired + Compressed.
	// Falls back to active if Anonymous pages is unavailable.
	appPages := anonymous - purgeable
	if anonymous == 0 {
		appPages = active
	}
	if appPages < 0 {
		appPages = 0
	}
	usedBytes := (appPages + wired + compressed) * pageSize
	usedPct = (usedBytes / totalBytes) * 100.0
	return
}

func readDisk(path string) (totalGB, usedGB, freeGB, usedPct float64) {
	var st syscall.Statfs_t
	if err := syscall.Statfs(path, &st); err != nil {
		if err := syscall.Statfs("/", &st); err != nil {
			return 0, 0, 0, 0
		}
	}
	bsize := float64(st.Bsize)
	// macOS Finder & System Settings display storage in SI decimal GB (1 GB = 1e9 bytes), not GiB (1024^3).
	const siGB = 1_000_000_000.0
	totalGB = float64(st.Blocks) * bsize / siGB
	freeGB = float64(st.Bavail) * bsize / siGB
	usedGB = totalGB - freeGB
	if usedGB < 0 {
		usedGB = 0
	}
	if totalGB > 0 {
		usedPct = (usedGB / totalGB) * 100.0
	}
	return
}

var (
	batMu               sync.Mutex
	batCheckedOnce      bool
	batDesktopNoBattery bool
	batLastAt           time.Time
	batCachedPct        = -1
	batCachedCharging   bool
	batCachedHealth     = -1
	batCachedCycles     = -1
)

// IsOnBattery returns true only for laptops currently unplugged (reads cached state, zero subprocesses).
func IsOnBattery() bool {
	batMu.Lock()
	defer batMu.Unlock()
	return batCheckedOnce && !batDesktopNoBattery && batCachedPct >= 0 && !batCachedCharging
}

// readBattery reads battery percentage, charging, health, and cycles in ONE `ioreg` call.
// Permanently skips desktop Macs (Mac Mini/Studio) after first check, and caches laptop battery for 3 minutes.
func readBattery() (pct int, charging bool, healthPct int, cycles int) {
	batMu.Lock()
	if batDesktopNoBattery {
		batMu.Unlock()
		return -1, false, -1, -1
	}
	if batCheckedOnce && time.Since(batLastAt) < 3*time.Minute {
		p, ch, h, cy := batCachedPct, batCachedCharging, batCachedHealth, batCachedCycles
		batMu.Unlock()
		return p, ch, h, cy
	}
	batMu.Unlock()

	pct, healthPct, cycles = -1, -1, -1
	ioOut := runQuick("/usr/sbin/ioreg", "-r", "-c", "AppleSmartBattery", "-d", "1")
	if ioOut == "" || !strings.Contains(ioOut, "CurrentCapacity") {
		batMu.Lock()
		batCheckedOnce = true
		batDesktopNoBattery = true
		batMu.Unlock()
		return -1, false, -1, -1
	}
	if m := reCurCap.FindStringSubmatch(ioOut); len(m) == 2 {
		if v, err := strconv.Atoi(m[1]); err == nil {
			pct = v
		}
	}
	if strings.Contains(ioOut, `"ExternalConnected" = Yes`) || strings.Contains(ioOut, `"IsCharging" = Yes`) {
		charging = true
	}
	if m := reCycles.FindStringSubmatch(ioOut); len(m) == 2 {
		cycles, _ = strconv.Atoi(m[1])
	}
	mMax := reMaxCap.FindStringSubmatch(ioOut)
	mDes := reDesign.FindStringSubmatch(ioOut)
	if len(mMax) == 2 && len(mDes) == 2 {
		mx, _ := strconv.ParseFloat(mMax[1], 64)
		ds, _ := strconv.ParseFloat(mDes[1], 64)
		if ds > 0 && mx > 0 {
			healthPct = int(mx*100.0/ds + 0.5)
		}
	}
	batMu.Lock()
	batCheckedOnce = true
	batLastAt = time.Now()
	batCachedPct, batCachedCharging, batCachedHealth, batCachedCycles = pct, charging, healthPct, cycles
	batMu.Unlock()
	return
}

var (
	netMu     sync.Mutex
	prevNetRx uint64
	prevNetTx uint64
	prevNetAt time.Time
)

func readNetBytes() (rx, tx uint64) {
	out := runQuick("/usr/sbin/netstat", "-ibn")
	for _, line := range strings.Split(out, "\n") {
		f := strings.Fields(line)
		if len(f) < 10 {
			continue
		}
		if !strings.HasPrefix(f[0], "en") || !strings.HasPrefix(f[2], "<Link#") {
			continue
		}
		ib, err1 := strconv.ParseUint(f[len(f)-5], 10, 64)
		ob, err2 := strconv.ParseUint(f[len(f)-2], 10, 64)
		if err1 == nil && err2 == nil {
			rx += ib
			tx += ob
		}
	}
	return rx, tx
}

func readNetSpeedKBps() (rxKBps, txKBps float64) {
	netMu.Lock()
	defer netMu.Unlock()
	now := time.Now()
	rx, tx := readNetBytes()
	if prevNetAt.IsZero() {
		prevNetRx, prevNetTx, prevNetAt = rx, tx, now
		time.Sleep(500 * time.Millisecond)
		now = time.Now()
		rx, tx = readNetBytes()
	}
	dt := now.Sub(prevNetAt).Seconds()
	if dt > 0.05 && rx >= prevNetRx && tx >= prevNetTx {
		rxKBps = float64(rx-prevNetRx) / dt / 1024.0
		txKBps = float64(tx-prevNetTx) / dt / 1024.0
	}
	prevNetRx, prevNetTx, prevNetAt = rx, tx, now
	return rxKBps, txKBps
}

// scanProcesses collects Top-N CPU processes, Top-N Memory processes, active AI agents,
// self RSS, and total CPU% in ONE `ps` call (zero extra subprocesses!).
func scanProcesses(limit int) (topProcs []model.ProcInfo, topMemProcs []model.ProcInfo, activeAgents []string, selfRSSMB float64, cpuUsedPct float64) {
	out := runQuick("/bin/ps", "-Aceo", "pid=,pcpu=,rss=,comm=")
	selfPID := os.Getpid()
	candidates := []struct {
		name string
		key  string
	}{
		{"Orca", "orca"},
		{"Muse", "muse"},
		{"Antigravity", "antigravity"},
		{"Claude Code", "claude"},
		{"Codex", "codex"},
		{"GitHub Copilot", "copilot"},
		{"DeepSeek", "deepseek"},
		{"OpenCode", "opencode"},
	}
	agentFound := make([]bool, len(candidates))
	var procs []model.ProcInfo
	var cpuSum float64

	for _, line := range strings.Split(out, "\n") {
		line = strings.TrimSpace(line)
		if line == "" {
			continue
		}
		f := strings.Fields(line)
		if len(f) < 4 {
			continue
		}
		pid, err0 := strconv.Atoi(f[0])
		cpu, err1 := strconv.ParseFloat(f[1], 64)
		rssKB, err2 := strconv.ParseFloat(f[2], 64)
		if err0 != nil || err1 != nil || err2 != nil {
			continue
		}
		cpuSum += cpu
		if pid == selfPID {
			selfRSSMB = rssKB / 1024.0
			continue // Exclude self from Top-N procs (observer effect when Mac is idle)
		}
		name := strings.Join(f[3:], " ")
		if idx := strings.LastIndex(name, "/"); idx >= 0 {
			name = name[idx+1:]
		}
		if name == "ps" {
			continue
		}
		low := strings.ToLower(name)
		for i, c := range candidates {
			if !agentFound[i] && strings.Contains(low, c.key) {
				agentFound[i] = true
			}
		}
		procs = append(procs, model.ProcInfo{
			Name:   name,
			CPUPct: round2(cpu),
			MemMB:  round2(rssKB / 1024.0),
		})
	}
	cores := float64(runtime.NumCPU())
	if cores <= 0 {
		cores = 1
	}
	cpuUsedPct = cpuSum / cores
	if cpuUsedPct > 100 {
		cpuUsedPct = 100
	}
	for i, c := range candidates {
		if agentFound[i] {
			activeAgents = append(activeAgents, c.name)
		}
	}
	memProcs := make([]model.ProcInfo, len(procs))
	copy(memProcs, procs)
	sort.Slice(procs, func(i, j int) bool {
		if procs[i].CPUPct != procs[j].CPUPct {
			return procs[i].CPUPct > procs[j].CPUPct
		}
		return procs[i].MemMB > procs[j].MemMB
	})
	if len(procs) > limit {
		procs = procs[:limit]
	}
	sort.Slice(memProcs, func(i, j int) bool {
		if memProcs[i].MemMB != memProcs[j].MemMB {
			return memProcs[i].MemMB > memProcs[j].MemMB
		}
		return memProcs[i].CPUPct > memProcs[j].CPUPct
	})
	if len(memProcs) > limit {
		memProcs = memProcs[:limit]
	}
	return procs, memProcs, activeAgents, selfRSSMB, cpuUsedPct
}

func round2(v float64) float64 {
	return float64(int64(v*100+0.5)) / 100
}
