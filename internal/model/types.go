package model

import "time"

// TokenBucket aggregates exact token metrics for one (day, tool, model) tuple.
type TokenBucket struct {
	Input           int64 `json:"input"`
	Output          int64 `json:"output"`
	ReasoningOutput int64 `json:"reasoning_output,omitempty"`
	CacheRead       int64 `json:"cache_read"`
	CacheWrite      int64 `json:"cache_write"`
	Events          int64 `json:"events"`
}

func (b *TokenBucket) Add(delta TokenBucket) {
	b.Input += delta.Input
	b.Output += delta.Output
	b.ReasoningOutput += delta.ReasoningOutput
	b.CacheRead += delta.CacheRead
	b.CacheWrite += delta.CacheWrite
	b.Events += delta.Events
}

func (b TokenBucket) Total() int64 {
	return b.Input + b.Output + b.CacheRead + b.CacheWrite
}

func (b TokenBucket) CacheHitRate() float64 {
	denom := b.Input + b.CacheRead
	if denom <= 0 {
		return 0
	}
	return float64(b.CacheRead) * 100.0 / float64(denom)
}

// ProcInfo represents a top resource-consuming process on the host.
type ProcInfo struct {
	PID    int     `json:"pid,omitempty"`
	Name   string  `json:"name"`
	CPUPct float64 `json:"cpu_pct"`
	MemMB  float64 `json:"mem_mb"`
}

// HostStatus represents live M1 Pro / Mac mini presence and lightweight hardware telemetry.
type HostStatus struct {
	Hostname         string     `json:"hostname"`
	DeviceLabel      string     `json:"device_label"`
	Online           bool       `json:"online"`
	Presence         string     `json:"presence"` // active | working | idle | away
	ScreenLocked     bool       `json:"screen_locked"`
	IdleSeconds      int64      `json:"idle_seconds"`
	UptimeSeconds    int64      `json:"uptime_seconds"`
	CPUCores         int        `json:"cpu_cores"`
	CPUUsedPct       float64    `json:"cpu_used_pct"`
	Load1            float64    `json:"load_1m"`
	MemUsedPct       float64    `json:"mem_used_pct"`
	MemTotalGB       float64    `json:"mem_total_gb"`
	DiskUsedGB       float64    `json:"disk_used_gb"`
	DiskFreeGB       float64    `json:"disk_free_gb"`
	DiskTotalGB      float64    `json:"disk_total_gb"`
	DiskUsedPct      float64    `json:"disk_used_pct"`
	NetRxKBps        float64    `json:"net_rx_kbps"`
	NetTxKBps        float64    `json:"net_tx_kbps"`
	TopProcs         []ProcInfo `json:"top_procs,omitempty"`
	TopMemProcs      []ProcInfo `json:"top_mem_procs,omitempty"`
	BatteryPct       int        `json:"battery_pct"` // -1 if desktop (Mac mini)
	Charging         bool     `json:"charging"`
	BatteryHealthPct int      `json:"battery_health_pct"` // -1 if N/A
	BatteryCycles    int      `json:"battery_cycles"`     // -1 if N/A
	ActiveAgents     []string `json:"active_agents"`
	ExporterRSSMB    float64  `json:"exporter_rss_mb"`
	CheckedAt        string   `json:"checked_at"`
}

// BalanceDayStat tracks real daily prepaid spend (immune to mid-day top-ups).
type BalanceDayStat struct {
	StartCNY  float64 `json:"start_cny"`
	LatestCNY float64 `json:"latest_cny"`
	SpentCNY  float64 `json:"spent_cny"`
}

// QuotaInfo reflects live subscription quota or prepaid balance read from Orca.
type QuotaInfo struct {
	Provider       string             `json:"provider"`
	Account        string             `json:"account"`
	PlanType       string             `json:"plan_type,omitempty"`
	Status         string             `json:"status"`
	FiveHourUsed   float64            `json:"five_hour_used_pct,omitempty"`
	FiveHourReset  int64              `json:"five_hour_resets_at_ms,omitempty"`
	WeeklyUsed     float64            `json:"weekly_used_pct,omitempty"`
	WeeklyReset    int64              `json:"weekly_resets_at_ms,omitempty"`
	BurnRatePctHr  float64            `json:"burn_rate_pct_hr,omitempty"`
	EstExhaustMins int                `json:"est_exhaust_mins,omitempty"`
	Buckets        map[string]float64 `json:"buckets_used_pct,omitempty"`
	BalanceCNY     *float64           `json:"balance_cny,omitempty"`
	SpentTodayCNY  *float64           `json:"spent_today_cny,omitempty"`
	Spent7dCNY     *float64           `json:"spent_7d_cny,omitempty"`
	CheckedAt      string             `json:"checked_at"`
}

// NodeHourStat tracks per-hour Surge probe counts for the 24h health heatmap.
type NodeHourStat struct {
	Green  int `json:"g,omitempty"`
	Orange int `json:"o,omitempty"`
	Red    int `json:"r,omitempty"`
}

// NodeLatency holds live per-node latency & health tested directly by local Surge CLI.
type NodeLatency struct {
	Name         string   `json:"name"`
	Group        string   `json:"group"`
	SwitchGroup  string   `json:"switch_group,omitempty"` // Real manual-selection group containing this node (never hardcoded)
	OK           bool     `json:"ok"`
	Level        string   `json:"level"` // green | orange | red
	RTTMs        int      `json:"rtt_ms,omitempty"`
	TCPMs        int      `json:"tcp_ms,omitempty"`
	TotalMs      int      `json:"total_ms,omitempty"`
	Error        string   `json:"error,omitempty"`
	Slots24h     string   `json:"slots_24h,omitempty"`      // 24 chars for 00..23: g=绿稳, o=黄抖, r=红断, .=未采集
	Uptime24hPct *float64 `json:"uptime_24h_pct,omitempty"` // nil if no probes yet; 0..100 when collected
}

// EgressTZInfo describes the detected location & IANA timezone of the active AI proxy exit.
type EgressTZInfo struct {
	Node    string `json:"node,omitempty"`
	Country string `json:"country,omitempty"`
	City    string `json:"city,omitempty"`
	TZ      string `json:"tz,omitempty"`     // e.g. America/Los_Angeles, Asia/Tokyo
	Locale  string `json:"locale,omitempty"` // e.g. en_US.UTF-8
}

// NetSnapshot reflects read-only Surge policy hit state and live node latencies.
type NetSnapshot struct {
	SurgeRunning bool              `json:"surge_running"`
	Groups       map[string]string `json:"groups,omitempty"`
	Selected     map[string]string `json:"selected,omitempty"`
	Nodes        []NodeLatency     `json:"nodes,omitempty"`
	AIExitTZ     *EgressTZInfo     `json:"ai_exit_tz,omitempty"`
	CheckedAt    string            `json:"checked_at,omitempty"`
}

// DaySummary is a compact per-day rollup for Muse charts (7d / 30d).
type DaySummary struct {
	Date            string                 `json:"date"`
	Total           TokenBucket            `json:"total"`
	CacheHitRatePct float64                `json:"cache_hit_rate_pct"`
	ByTool          map[string]TokenBucket `json:"by_tool"`
}

// CostSummary estimates equivalent public API USD value and Prompt Cache savings.
type CostSummary struct {
	PricingVersion       string             `json:"pricing_version,omitempty"`
	TodayUSD             float64            `json:"today_usd"`
	TodayCacheSavedUSD   float64            `json:"today_cache_saved_usd"`
	Last30dUSD           float64            `json:"last_30d_usd"`
	Last30dCacheSavedUSD float64            `json:"last_30d_cache_saved_usd"`
	GrandUSD             float64            `json:"grand_usd"`
	GrandCacheSavedUSD   float64            `json:"grand_cache_saved_usd"`
	ByToolTodayUSD       map[string]float64 `json:"by_tool_today_usd,omitempty"`
	PricingNote          string             `json:"pricing_note"`
}

// AlertItem represents a high-signal warning surfaced to the dashboard's Today tab.
type AlertItem struct {
	Level    string `json:"level"`    // warn | error
	Category string `json:"category"` // network | quota | host
	Message  string `json:"message"`
}

// ModelUsageItem is a sorted per-model usage & cost breakdown for dashboard rankings.
type ModelUsageItem struct {
	Tool            string  `json:"tool"`
	Model           string  `json:"model"`
	Input           int64   `json:"input"`
	Output          int64   `json:"output"`
	CacheRead       int64   `json:"cache_read"`
	CacheWrite      int64   `json:"cache_write,omitempty"`
	Events          int64   `json:"events"`
	CacheHitRatePct float64 `json:"cache_hit_rate_pct"`
	USD             float64 `json:"usd"`
	CacheSavedUSD   float64 `json:"cache_saved_usd"`
}

// SummaryResponse is the main JSON payload served to Muse at GET /api/v1/summary.
type SummaryResponse struct {
	SchemaVersion int                    `json:"schema_version"`
	ContentHash   string                 `json:"content_hash,omitempty"`
	GeneratedAt   time.Time              `json:"generated_at"`
	Host          HostStatus             `json:"host"`
	Quotas        []QuotaInfo            `json:"quotas,omitempty"`
	Network       *NetSnapshot           `json:"network,omitempty"`
	Cost          *CostSummary           `json:"cost,omitempty"`
	Alerts        []AlertItem            `json:"alerts,omitempty"`
	GrandTotal    TokenBucket            `json:"grand_total"`
	Today         DaySummary             `json:"today"`
	TodayByModel  []ModelUsageItem       `json:"today_by_model,omitempty"`
	AllByModel    []ModelUsageItem       `json:"all_by_model,omitempty"`
	Last7Days     []DaySummary           `json:"last_7_days"`
	Last30Days    []DaySummary           `json:"last_30_days"`
	ByTool        map[string]TokenBucket `json:"by_tool"`
	ByToolModel   map[string]TokenBucket `json:"by_tool_model"`
	CollectorMeta CollectorMeta          `json:"collector_meta"`
}

// ProviderHealth summarizes the live status of each registered AI log provider.
type ProviderHealth struct {
	Provider    string `json:"provider"`
	Status      string `json:"status"` // ok | idle
	EventsToday int64  `json:"events_today"`
	EventsTotal int64  `json:"events_total"`
}

type CollectorMeta struct {
	FilesTracked   int              `json:"files_tracked"`
	WatchedFDs     int              `json:"watched_fds,omitempty"`
	WatchMode      string           `json:"watch_mode,omitempty"`
	Timezone       string           `json:"timezone,omitempty"`
	LastScanMs     int64            `json:"last_scan_ms"`
	LastScanAt     string           `json:"last_scan_at"`
	DedupeMode     string           `json:"dedupe_mode"`
	ExactNote      string           `json:"exact_note"`
	ProviderHealth []ProviderHealth `json:"provider_health,omitempty"`
}

// CostTodayDTO is the compact today-only cost struct inside LiveSnapshot.
type CostTodayDTO struct {
	TodayUSD           float64 `json:"today_usd"`
	TodayCacheSavedUSD float64 `json:"today_cache_saved_usd"`
}

// LiveSnapshot is the strongly-typed Schema v2 hot payload written to live.json and /api/v1/live.
type LiveSnapshot struct {
	SchemaVersion int              `json:"schema_version"`
	ContentHash   string           `json:"content_hash"`
	TS            string           `json:"ts"`
	Host          HostStatus       `json:"host"`
	Today         DaySummary       `json:"today"`
	TodayByModel  []ModelUsageItem `json:"today_by_model,omitempty"`
	CostToday     CostTodayDTO     `json:"cost_today"`
	Alerts        []AlertItem      `json:"alerts,omitempty"`
	WatchMode     string           `json:"watch_mode,omitempty"`
	WatchedFDs    int              `json:"watched_fds,omitempty"`
}

// DetailSnapshot is the strongly-typed Schema v2 warm payload written to detail.json and /api/v1/detail.
type DetailSnapshot struct {
	SchemaVersion int                    `json:"schema_version"`
	ContentHash   string                 `json:"content_hash"`
	TS            string                 `json:"ts"`
	Quotas        []QuotaInfo            `json:"quotas,omitempty"`
	Network       *NetSnapshot           `json:"network,omitempty"`
	Cost          *CostSummary           `json:"cost,omitempty"`
	Last7Days     []DaySummary           `json:"last_7d"`
	ByTool        map[string]TokenBucket `json:"by_tool"`
	AllByModel    []ModelUsageItem       `json:"all_by_model,omitempty"`
	Grand         TokenBucket            `json:"grand"`
	CollectorMeta CollectorMeta          `json:"collector_meta"`
}

// CompactSnapshot is the strongly-typed backward-compatible payload written to latest-compact.json.
type CompactSnapshot struct {
	SchemaVersion int                    `json:"schema_version"`
	ContentHash   string                 `json:"content_hash"`
	TS            string                 `json:"ts"`
	Host          HostStatus             `json:"host"`
	Quotas        []QuotaInfo            `json:"quotas,omitempty"`
	Network       *NetSnapshot           `json:"network,omitempty"`
	Cost          *CostSummary           `json:"cost,omitempty"`
	Alerts        []AlertItem            `json:"alerts,omitempty"`
	Grand         TokenBucket            `json:"grand"`
	Today         DaySummary             `json:"today"`
	TodayByModel  []ModelUsageItem       `json:"today_by_model,omitempty"`
	Last7Days     []DaySummary           `json:"last_7d"`
	ByTool        map[string]TokenBucket `json:"by_tool"`
	ScanMs        int64                  `json:"scan_ms"`
	Files         int                    `json:"files"`
	WatchMode     string                 `json:"watch_mode,omitempty"`
}
