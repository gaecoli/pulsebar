package collector

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"syscall"
	"time"

	"pulsebar/internal/cursor"
	"pulsebar/internal/model"
)

var readerPool = sync.Pool{
	New: func() any {
		return bufio.NewReaderSize(nil, 32*1024)
	},
}

const maxWalkDepth = 5

func shouldSkipDir(name string) bool {
	switch name {
	case "builtin", "scratch", "mcp", "tasks", "steps", ".git", "node_modules",
		"Cache", "Code Cache", "GPUCache", ".user_uploaded", "artifacts", "media", "attachments", "tmp":
		return true
	}
	return false
}

func exceedDepth(root, path string) bool {
	if path == root {
		return false
	}
	rel := strings.TrimPrefix(path, root)
	return strings.Count(rel, string(os.PathSeparator)) > maxWalkDepth
}

type Engine struct {
	Home          string
	StatePath     string
	State         *cursor.State
	OrcaBin       string
	stateDirty    bool
	lastStateSave time.Time
}

func NewEngine(home, statePath string) (*Engine, error) {
	st, err := cursor.Load(statePath)
	if err != nil {
		return nil, err
	}
	orcaBin, _ := exec.LookPath("orca")
	return &Engine{
		Home:      home,
		StatePath: statePath,
		State:     st,
		OrcaBin:   orcaBin,
	}, nil
}

// ActiveFiles returns up to maxFiles recently modified log files + parent dirs for kqueue watching.
func (e *Engine) WatchTargets(maxFiles int) []string {
	type fileMtime struct {
		path  string
		mtime time.Time
	}
	cutoff := time.Now().Add(-24 * time.Hour)
	var active []fileMtime
	dirSet := make(map[string]struct{})

	for _, p := range AllLineProviders() {
		for _, tgt := range p.Targets(e.Home) {
			if _, err := os.Stat(tgt.Root); err != nil {
				continue
			}
			dirSet[tgt.Root] = struct{}{}
			_ = filepath.WalkDir(tgt.Root, func(path string, d os.DirEntry, err error) error {
				if err != nil {
					return nil
				}
				if d.IsDir() {
					if path != tgt.Root && (shouldSkipDir(d.Name()) || exceedDepth(tgt.Root, path)) {
						return filepath.SkipDir
					}
					return nil
				}
				if !strings.HasSuffix(d.Name(), tgt.Suffix) {
					return nil
				}
				if info, err := d.Info(); err == nil && info.ModTime().After(cutoff) {
					active = append(active, fileMtime{path: path, mtime: info.ModTime()})
					dirSet[filepath.Dir(path)] = struct{}{}
				}
				return nil
			})
		}
	}
	sort.Slice(active, func(i, j int) bool { return active[i].mtime.After(active[j].mtime) })
	if len(active) > maxFiles {
		active = active[:maxFiles]
	}
	out := make([]string, 0, len(active)+len(dirSet))
	for _, f := range active {
		out = append(out, f.path)
	}
	for d := range dirSet {
		if len(out) >= maxFiles+16 {
			break
		}
		out = append(out, d)
	}
	return out
}

// ScanPaths performs an O(1) targeted incremental scan on specific paths reported by kqueue.
// Falls back to full ScanIncremental if any changed path is a directory (new file creation).
func (e *Engine) ScanPaths(paths []string) (durationMs int64, changed bool) {
	if len(paths) == 0 {
		return e.ScanIncremental()
	}
	start := time.Now()
	needFull := false
	for _, p := range paths {
		info, err := os.Stat(p)
		if err != nil || info.IsDir() {
			needFull = true
			break
		}
		if e.scanSingleFile(p, info) {
			changed = true
		}
	}
	if needFull {
		return e.ScanIncremental()
	}
	durationMs = time.Since(start).Milliseconds()
	e.State.LastScanMs = durationMs
	e.State.LastScanAt = time.Now().Format(time.RFC3339)
	if changed {
		e.stateDirty = true
		e.maybeFlushState(false)
	}
	return durationMs, changed
}

func (e *Engine) scanSingleFile(path string, info os.FileInfo) bool {
	for _, p := range AllLineProviders() {
		for _, tgt := range p.Targets(e.Home) {
			if strings.HasPrefix(path, tgt.Root) && strings.HasSuffix(info.Name(), tgt.Suffix) {
				return e.processFile(path, info, func(line []byte, fc *cursor.FileCursor) {
					p.ParseLine(line, fc, e.State)
				})
			}
		}
	}
	return false
}

// FlushState forces saving state.json to disk if dirty (used on shutdown and 60s ticker).
func (e *Engine) FlushState() {
	e.maybeFlushState(true)
}

func (e *Engine) maybeFlushState(force bool) {
	if !e.stateDirty {
		return
	}
	if !force && time.Since(e.lastStateSave) < 30*time.Second {
		return
	}
	if err := e.State.Save(e.StatePath); err == nil {
		e.stateDirty = false
		e.lastStateSave = time.Now()
	}
}

// ScanIncremental scans only newly appended bytes across all registered AI providers.
func (e *Engine) ScanIncremental() (durationMs int64, changed bool) {
	start := time.Now()

	for _, p := range AllLineProviders() {
		for _, tgt := range p.Targets(e.Home) {
			if e.scanDir(tgt.Root, tgt.Suffix, func(line []byte, fc *cursor.FileCursor) {
				p.ParseLine(line, fc, e.State)
			}) {
				changed = true
			}
		}
	}
	for _, dbp := range AllDBProviders() {
		if dbp.Scan(e.Home, e.State) {
			changed = true
		}
	}

	durationMs = time.Since(start).Milliseconds()
	e.State.LastScanMs = durationMs
	e.State.LastScanAt = time.Now().Format(time.RFC3339)
	if changed {
		e.stateDirty = true
	}
	e.maybeFlushState(false)
	return durationMs, changed
}

type lineHandler func(line []byte, fc *cursor.FileCursor)

func (e *Engine) scanDir(root, suffix string, fn lineHandler) bool {
	if _, err := os.Stat(root); err != nil {
		return false
	}
	changed := false
	_ = filepath.WalkDir(root, func(path string, d os.DirEntry, err error) error {
		if err != nil {
			return nil
		}
		if d.IsDir() {
			if path != root && (shouldSkipDir(d.Name()) || exceedDepth(root, path)) {
				return filepath.SkipDir
			}
			return nil
		}
		if !strings.HasSuffix(d.Name(), suffix) {
			return nil
		}
		info, err := d.Info()
		if err != nil {
			return nil
		}
		if e.processFile(path, info, fn) {
			changed = true
		}
		return nil
	})
	return changed
}

func (e *Engine) processFile(path string, info os.FileInfo, fn lineHandler) bool {
	var dev, inode uint64
	if st, ok := info.Sys().(*syscall.Stat_t); ok {
		dev = uint64(st.Dev)
		inode = st.Ino
	}
	size := info.Size()
	mtimeNS := info.ModTime().UnixNano()
	fc, exists := e.State.Files[path]
	if exists &&
		fc.Inode == inode &&
		(fc.DeviceID == 0 || fc.DeviceID == dev) &&
		fc.Offset == size &&
		fc.LastSize == size &&
		(fc.MTimeNS == 0 || fc.MTimeNS == mtimeNS) {
		return false // Fast path: zero file open, zero allocation
	}
	// Reset cursor on new file, rotated/replaced file (dev/inode change), truncation, or in-place rewrite
	sameSizeRewrite := exists && fc.Offset == size && fc.MTimeNS != 0 && fc.MTimeNS != mtimeNS
	if !exists || fc.Inode != inode || (fc.DeviceID != 0 && fc.DeviceID != dev) || size < fc.Offset || sameSizeRewrite {
		fc = &cursor.FileCursor{DeviceID: dev, Inode: inode, MTimeNS: mtimeNS}
		e.State.Files[path] = fc
	} else {
		fc.DeviceID = dev
	}
	progressed := e.readIncremental(path, fc, fn)
	fc.LastSize = size
	fc.MTimeNS = mtimeNS
	return progressed
}

const maxLineBytes = 8 * 1024 * 1024 // 8 MiB guard against malformed lines without '\n'

func (e *Engine) readIncremental(path string, fc *cursor.FileCursor, fn lineHandler) bool {
	f, err := os.Open(path)
	if err != nil {
		return false
	}
	defer f.Close()

	if fc.Offset > 0 {
		if _, err := f.Seek(fc.Offset, io.SeekStart); err != nil {
			return false
		}
	}
	reader := readerPool.Get().(*bufio.Reader)
	reader.Reset(f)
	defer func() {
		reader.Reset(nil)
		readerPool.Put(reader)
	}()
	var consumed int64
	progressed := false

	for {
		line, err := reader.ReadBytes('\n')
		if len(line) > 0 {
			if line[len(line)-1] == '\n' {
				consumed += int64(len(line))
				if len(line) <= maxLineBytes {
					trimmed := bytes.TrimSpace(line)
					if len(trimmed) > 2 && bytes.Contains(trimmed, []byte("token")) {
						fn(trimmed, fc)
					}
				}
				progressed = true
			}
		}
		if err != nil {
			break
		}
	}
	fc.Offset += consumed
	return progressed
}

// FetchOrcaQuotas reads live Antigravity 5h/7d quotas via read-only `orca account list --json`.
func (e *Engine) FetchOrcaQuotas() []model.QuotaInfo {
	if e.OrcaBin == "" {
		return nil
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	out, err := exec.CommandContext(ctx, e.OrcaBin, "account", "list", "--json").Output()
	if err != nil || len(out) == 0 {
		return nil
	}
	var resp struct {
		Result struct {
			RateLimits struct {
				AntigravityAccounts []struct {
					Email      string `json:"email"`
					Active     bool   `json:"active"`
					RateLimits struct {
						Status  string `json:"status"`
						Session *struct {
							UsedPercent float64 `json:"usedPercent"`
							ResetsAt    int64   `json:"resetsAt"`
						} `json:"session"`
						Weekly *struct {
							UsedPercent float64 `json:"usedPercent"`
							ResetsAt    int64   `json:"resetsAt"`
						} `json:"weekly"`
					} `json:"rateLimits"`
				} `json:"antigravityAccounts"`
				Copilot *struct {
					Status   string `json:"status"`
					PlanType string `json:"planType"`
					Buckets  []struct {
						Name        string  `json:"name"`
						UsedPercent float64 `json:"usedPercent"`
						ResetsAt    int64   `json:"resetsAt"`
					} `json:"buckets"`
					UsageMetadata struct {
						Account struct {
							ID string `json:"id"`
						} `json:"account"`
					} `json:"usageMetadata"`
				} `json:"copilot"`
				DeepSeek *struct {
					Status         string `json:"status"`
					PrepaidBalance *struct {
						Entries []struct {
							CurrencyCode string  `json:"currencyCode"`
							Total        float64 `json:"total"`
						} `json:"entries"`
					} `json:"prepaidBalance"`
				} `json:"deepseek"`
			} `json:"rateLimits"`
		} `json:"result"`
	}
	if err := json.Unmarshal(out, &resp); err != nil {
		return nil
	}
	now := time.Now().Format(time.RFC3339)
	var list []model.QuotaInfo
	for _, a := range resp.Result.RateLimits.AntigravityAccounts {
		q := model.QuotaInfo{
			Provider:  "antigravity",
			Account:   a.Email,
			Status:    a.RateLimits.Status,
			CheckedAt: now,
		}
		if a.RateLimits.Session != nil {
			q.FiveHourUsed = a.RateLimits.Session.UsedPercent
			q.FiveHourReset = a.RateLimits.Session.ResetsAt
		}
		if a.RateLimits.Weekly != nil {
			q.WeeklyUsed = a.RateLimits.Weekly.UsedPercent
			q.WeeklyReset = a.RateLimits.Weekly.ResetsAt
		}
		if a.Active {
			q.Status = "active:" + q.Status
		}
		list = append(list, q)
	}
	if cp := resp.Result.RateLimits.Copilot; cp != nil && cp.Status == "ok" {
		bm := make(map[string]float64, len(cp.Buckets))
		var reset int64
		for _, b := range cp.Buckets {
			bm[b.Name] = b.UsedPercent
			if b.ResetsAt > 0 {
				reset = b.ResetsAt
			}
		}
		list = append(list, model.QuotaInfo{
			Provider:    "copilot",
			Account:     cp.UsageMetadata.Account.ID,
			PlanType:    cp.PlanType,
			Status:      cp.Status,
			WeeklyReset: reset,
			Buckets:     bm,
			CheckedAt:   now,
		})
	}
	if ds := resp.Result.RateLimits.DeepSeek; ds != nil && ds.Status == "ok" && ds.PrepaidBalance != nil {
		for _, ent := range ds.PrepaidBalance.Entries {
			if ent.CurrencyCode == "CNY" {
				bal := ent.Total
				list = append(list, model.QuotaInfo{
					Provider:   "deepseek",
					Account:    "prepaid-api",
					Status:     ds.Status,
					BalanceCNY: &bal,
					CheckedAt:  now,
				})
				break
			}
		}
	}
	return list
}

// BuildRollups produces compact grand total, today, 7-day, and 30-day summaries.
func (e *Engine) BuildRollups() (grand model.TokenBucket, today model.DaySummary, last7, last30 []model.DaySummary, byTool, byToolModel map[string]model.TokenBucket) {
	byTool = make(map[string]model.TokenBucket)
	byToolModel = make(map[string]model.TokenBucket)
	dayMap := make(map[string]*model.DaySummary)

	for key, b := range e.State.Buckets {
		if b.Total() == 0 && b.Events == 0 {
			continue
		}
		parts := strings.SplitN(key, "|", 3)
		if len(parts) != 3 {
			continue
		}
		day, tool, mdl := parts[0], parts[1], parts[2]
		grand.Add(b)

		tb := byTool[tool]
		tb.Add(b)
		byTool[tool] = tb

		tmKey := tool + ":" + mdl
		tmb := byToolModel[tmKey]
		tmb.Add(b)
		byToolModel[tmKey] = tmb

		ds, ok := dayMap[day]
		if !ok {
			ds = &model.DaySummary{Date: day, ByTool: make(map[string]model.TokenBucket)}
			dayMap[day] = ds
		}
		ds.Total.Add(b)
		dt := ds.ByTool[tool]
		dt.Add(b)
		ds.ByTool[tool] = dt
	}

	for _, ds := range dayMap {
		ds.CacheHitRatePct = round2(ds.Total.CacheHitRate())
	}

	now := statsNow()
	todayStr := now.Format("2006-01-02")
	if ds, ok := dayMap[todayStr]; ok {
		today = *ds
	} else {
		today = model.DaySummary{Date: todayStr, ByTool: map[string]model.TokenBucket{}}
	}

	last7 = make([]model.DaySummary, 0, 7)
	last30 = make([]model.DaySummary, 0, 30)
	for i := 29; i >= 0; i-- {
		d := now.AddDate(0, 0, -i).Format("2006-01-02")
		var ds model.DaySummary
		if existing, ok := dayMap[d]; ok {
			ds = *existing
		} else {
			ds = model.DaySummary{Date: d, ByTool: map[string]model.TokenBucket{}}
		}
		last30 = append(last30, ds)
		if i < 7 {
			last7 = append(last7, ds)
		}
	}
	sort.Slice(last7, func(i, j int) bool { return last7[i].Date < last7[j].Date })
	sort.Slice(last30, func(i, j int) bool { return last30[i].Date < last30[j].Date })
	return
}

// modelPricing holds public API USD rates per 1M tokens.
type modelPricing struct {
	In         float64
	Out        float64
	CacheRead  float64
	CacheWrite float64
}

func lookupPricing(modelName string) modelPricing {
	m := strings.ToLower(modelName)
	switch {
	case strings.Contains(m, "opus-5") || strings.Contains(m, "opus-4-5") || strings.Contains(m, "opus-4.5"):
		return modelPricing{In: 5.0, Out: 25.0, CacheRead: 0.50, CacheWrite: 6.25}
	case strings.Contains(m, "opus"):
		return modelPricing{In: 15.0, Out: 75.0, CacheRead: 1.50, CacheWrite: 18.75}
	case strings.Contains(m, "sonnet"):
		return modelPricing{In: 3.0, Out: 15.0, CacheRead: 0.30, CacheWrite: 3.75}
	case strings.Contains(m, "haiku"):
		return modelPricing{In: 0.80, Out: 4.0, CacheRead: 0.08, CacheWrite: 1.0}
	case strings.Contains(m, "gemini") || strings.Contains(m, "neon") || strings.Contains(m, "antigravity"):
		return modelPricing{In: 1.25, Out: 10.0, CacheRead: 0.3125, CacheWrite: 1.25}
	case strings.Contains(m, "deepseek"):
		return modelPricing{In: 0.27, Out: 1.10, CacheRead: 0.07, CacheWrite: 0.27}
	case strings.Contains(m, "gpt-5") || strings.Contains(m, "codex") || strings.Contains(m, "o3") || strings.Contains(m, "o4"):
		return modelPricing{In: 1.25, Out: 10.0, CacheRead: 0.125, CacheWrite: 1.25}
	default:
		return modelPricing{In: 1.25, Out: 10.0, CacheRead: 0.125, CacheWrite: 1.25}
	}
}

func bucketCost(b model.TokenBucket, mdl string) (actualUSD, savedUSD float64) {
	p := lookupPricing(mdl)
	actualUSD = (float64(b.Input)*p.In +
		float64(b.Output)*p.Out +
		float64(b.CacheRead)*p.CacheRead +
		float64(b.CacheWrite)*p.CacheWrite) / 1e6
	noCacheUSD := (float64(b.Input+b.CacheRead)*p.In + float64(b.Output)*p.Out) / 1e6
	if noCacheUSD > actualUSD {
		savedUSD = noCacheUSD - actualUSD
	}
	return actualUSD, savedUSD
}

// EstimateCostSummary calculates equivalent public API USD value and Prompt Cache savings.
func (e *Engine) EstimateCostSummary() *model.CostSummary {
	now := statsNow()
	todayStr := now.Format("2006-01-02")
	cutoff30 := now.AddDate(0, 0, -29).Format("2006-01-02")

	var todayUSD, todaySaved, d30USD, d30Saved, grandUSD, grandSaved float64
	byToolToday := make(map[string]float64)

	for key, b := range e.State.Buckets {
		if b.Total() == 0 {
			continue
		}
		parts := strings.SplitN(key, "|", 3)
		if len(parts) != 3 {
			continue
		}
		day, tool, mdl := parts[0], parts[1], parts[2]
		act, sav := bucketCost(b, mdl)
		grandUSD += act
		grandSaved += sav
		if len(day) == 10 && day >= cutoff30 {
			d30USD += act
			d30Saved += sav
		}
		if day == todayStr {
			todayUSD += act
			todaySaved += sav
			byToolToday[tool] += act
		}
	}
	for k, v := range byToolToday {
		byToolToday[k] = round2(v)
	}
	return &model.CostSummary{
		PricingVersion:       "2026-12-standard",
		TodayUSD:             round2(todayUSD),
		TodayCacheSavedUSD:   round2(todaySaved),
		Last30dUSD:           round2(d30USD),
		Last30dCacheSavedUSD: round2(d30Saved),
		GrandUSD:             round2(grandUSD),
		GrandCacheSavedUSD:   round2(grandSaved),
		ByToolTodayUSD:       byToolToday,
		PricingNote:          "Equivalent public API USD (Gemini/Claude/GPT-5 standard rates); subscriptions cost less",
	}
}

// BuildModelRankings returns sorted per-model usage & USD cost breakdowns for today and all-time.
func (e *Engine) BuildModelRankings() (todayModels, allModels []model.ModelUsageItem) {
	todayStr := statsNow().Format("2006-01-02")
	todayMap := make(map[string]model.TokenBucket)
	allMap := make(map[string]model.TokenBucket)

	for key, b := range e.State.Buckets {
		if b.Total() == 0 && b.Events == 0 {
			continue
		}
		parts := strings.SplitN(key, "|", 3)
		if len(parts) != 3 {
			continue
		}
		day, tool, mdl := parts[0], parts[1], parts[2]
		tmKey := tool + "|" + mdl
		curAll := allMap[tmKey]
		curAll.Add(b)
		allMap[tmKey] = curAll

		if day == todayStr {
			curT := todayMap[tmKey]
			curT.Add(b)
			todayMap[tmKey] = curT
		}
	}

	toList := func(m map[string]model.TokenBucket) []model.ModelUsageItem {
		out := make([]model.ModelUsageItem, 0, len(m))
		for k, b := range m {
			parts := strings.SplitN(k, "|", 2)
			if len(parts) != 2 {
				continue
			}
			usd, saved := bucketCost(b, parts[1])
			out = append(out, model.ModelUsageItem{
				Tool:            parts[0],
				Model:           parts[1],
				Input:           b.Input,
				Output:          b.Output,
				CacheRead:       b.CacheRead,
				CacheWrite:      b.CacheWrite,
				Events:          b.Events,
				CacheHitRatePct: round2(b.CacheHitRate()),
				USD:             round2(usd),
				CacheSavedUSD:   round2(saved),
			})
		}
		sort.Slice(out, func(i, j int) bool {
			ti := out[i].Input + out[i].Output + out[i].CacheRead + out[i].CacheWrite
			tj := out[j].Input + out[j].Output + out[j].CacheRead + out[j].CacheWrite
			if ti != tj {
				return ti > tj
			}
			return out[i].Model < out[j].Model
		})
		return out
	}

	return toList(todayMap), toList(allMap)
}

var (
	statsTZMu sync.RWMutex
	statsLoc  = time.Local
)

// SetTimezone pins day-bucketing to a fixed IANA timezone so traveling never shifts historical buckets.
func SetTimezone(tzName string) string {
	statsTZMu.Lock()
	defer statsTZMu.Unlock()
	if tzName != "" && tzName != "Local" {
		if loc, err := time.LoadLocation(tzName); err == nil {
			statsLoc = loc
			return loc.String()
		}
	}
	statsLoc = time.Local
	return time.Local.String()
}

func statsNow() time.Time {
	statsTZMu.RLock()
	loc := statsLoc
	statsTZMu.RUnlock()
	return time.Now().In(loc)
}

func (e *Engine) BuildProviderHealth(today model.DaySummary, byTool map[string]model.TokenBucket) []model.ProviderHealth {
	names := make([]string, 0, len(AllLineProviders())+len(AllDBProviders()))
	for _, p := range AllLineProviders() {
		names = append(names, p.Name())
	}
	for _, p := range AllDBProviders() {
		names = append(names, p.Name())
	}
	sort.Strings(names)
	out := make([]model.ProviderHealth, 0, len(names))
	for _, name := range names {
		tot := byTool[name].Events
		tod := today.ByTool[name].Events
		status := "idle"
		if tot > 0 {
			status = "ok"
		}
		out = append(out, model.ProviderHealth{
			Provider:    name,
			Status:      status,
			EventsToday: tod,
			EventsTotal: tot,
		})
	}
	return out
}

func isoDay(ts string) string {
	if len(ts) >= 10 {
		if t, err := time.Parse(time.RFC3339Nano, ts); err == nil {
			statsTZMu.RLock()
			loc := statsLoc
			statsTZMu.RUnlock()
			return t.In(loc).Format("2006-01-02")
		}
		return ts[:10]
	}
	return "unknown"
}

func round2(v float64) float64 {
	return float64(int64(v*100+0.5)) / 100
}
