package cursor

import (
	"encoding/json"
	"fmt"
	"log"
	"os"
	"sort"
	"strings"
	"time"

	"mac-muse-exporter/internal/model"
)

// FileCursor tracks incremental read position, file entity identity, and bounded per-file dedupe state.
type FileCursor struct {
	DeviceID       uint64                       `json:"dev,omitempty"`
	Inode          uint64                       `json:"inode"`
	Offset         int64                        `json:"offset"`
	LastSize       int64                        `json:"last_size"`
	MTimeNS        int64                        `json:"mtime_ns,omitempty"`
	LastModel      string                       `json:"last_model,omitempty"`
	CodexLastTotal int64                        `json:"codex_last_total,omitempty"`
	MaxStep        int                          `json:"max_step,omitempty"`
	ClaudeSeen     map[string]claudePrev        `json:"claude_seen,omitempty"`
	MuseSeenIDs    map[string]struct{}          `json:"muse_seen_ids,omitempty"`
	DayToolModel   map[string]model.TokenBucket `json:"-"` // not persisted per file; merged globally
}

type claudePrev struct {
	Key    string            `json:"k"` // date|model
	Bucket model.TokenBucket `json:"b"`
	Seq    int64             `json:"s,omitempty"`
}

// State is the single persisted incremental ledger (~tens of KB).
type State struct {
	Version      int                                      `json:"version"`
	Timezone     string                                   `json:"timezone,omitempty"`
	Files        map[string]*FileCursor                   `json:"files"`
	SQLiteRowIDs map[string]int64                         `json:"sqlite_rowids"`
	Buckets      map[string]model.TokenBucket             `json:"buckets"`                 // key: "YYYY-MM-DD|tool|model"
	NodeHours    map[string]map[string]model.NodeHourStat `json:"node_hours,omitempty"`    // node -> "YYYY-MM-DDTHH" -> counts
	BalanceDaily map[string]model.BalanceDayStat          `json:"balance_daily,omitempty"` // "provider|YYYY-MM-DD" -> spend
	LastScanAt   string                                   `json:"last_scan_at"`
	LastScanMs   int64                                    `json:"last_scan_ms"`
}

func NewState() *State {
	return &State{
		Version:      2,
		Files:        make(map[string]*FileCursor),
		SQLiteRowIDs: make(map[string]int64),
		Buckets:      make(map[string]model.TokenBucket),
		NodeHours:    make(map[string]map[string]model.NodeHourStat),
		BalanceDaily: make(map[string]model.BalanceDayStat),
	}
}

func normalizeState(st *State) *State {
	if st.Version < 2 {
		st.Version = 2
	}
	if st.Files == nil {
		st.Files = make(map[string]*FileCursor)
	}
	if st.SQLiteRowIDs == nil {
		st.SQLiteRowIDs = make(map[string]int64)
	}
	if st.Buckets == nil {
		st.Buckets = make(map[string]model.TokenBucket)
	}
	if st.NodeHours == nil {
		st.NodeHours = make(map[string]map[string]model.NodeHourStat)
	}
	if st.BalanceDaily == nil {
		st.BalanceDaily = make(map[string]model.BalanceDayStat)
	}
	return st
}

// Load reads state.json; if corrupted, preserves the corrupt copy and automatically recovers from state.json.bak.
func Load(path string) (*State, error) {
	st, err := loadSingle(path)
	if err == nil {
		return st, nil
	}
	if os.IsNotExist(err) {
		if bak, berr := loadSingle(path + ".bak"); berr == nil {
			log.Printf("recovered state from backup %s.bak", path)
			return bak, nil
		}
		return NewState(), nil
	}
	corruptPath := fmt.Sprintf("%s.corrupt.%d", path, time.Now().Unix())
	_ = os.Rename(path, corruptPath)
	log.Printf("state %s corrupt (%v); preserved at %s, attempting backup recovery", path, err, corruptPath)
	if bak, berr := loadSingle(path + ".bak"); berr == nil {
		log.Printf("successfully recovered state from %s.bak", path)
		return bak, nil
	}
	return NewState(), nil
}

func loadSingle(path string) (*State, error) {
	b, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	if len(b) == 0 {
		return nil, fmt.Errorf("empty state file")
	}
	st := NewState()
	if err := json.Unmarshal(b, st); err != nil {
		return nil, err
	}
	return normalizeState(st), nil
}

// Compact prunes stale dedupe maps (sliding-window eviction), removes deleted files,
// rolls up daily buckets older than 90 days, and prunes node hourly history older than 48h.
func (s *State) Compact(now time.Time) {
	staleCutoff := now.AddDate(0, 0, -7)
	for path, fc := range s.Files {
		info, err := os.Stat(path)
		if err != nil {
			if os.IsNotExist(err) {
				delete(s.Files, path)
			}
			continue
		}
		if info.ModTime().Before(staleCutoff) {
			fc.ClaudeSeen = nil
			fc.MuseSeenIDs = nil
		} else {
			if len(fc.ClaudeSeen) > 2000 {
				pruneClaudeSeen(fc, 500)
			}
			if len(fc.MuseSeenIDs) > 2000 {
				pruneStringSet(fc.MuseSeenIDs, 500)
			}
		}
	}

	rollupCutoff := now.AddDate(0, 0, -90).Format("2006-01-02")
	for k, b := range s.Buckets {
		parts := strings.SplitN(k, "|", 3)
		if len(parts) != 3 {
			continue
		}
		day, tool, mdl := parts[0], parts[1], parts[2]
		if len(day) == 10 && day < rollupCutoff {
			monthKey := day[:7] + "|" + tool + "|" + mdl
			cur := s.Buckets[monthKey]
			cur.Add(b)
			s.Buckets[monthKey] = cur
			delete(s.Buckets, k)
		}
	}

	hourCutoff := now.Add(-48 * time.Hour).Format("2006-01-02T15")
	for node, hours := range s.NodeHours {
		for hk := range hours {
			if hk < hourCutoff {
				delete(hours, hk)
			}
		}
		if len(hours) == 0 {
			delete(s.NodeHours, node)
		}
	}

	balCutoff := now.AddDate(0, 0, -30).Format("2006-01-02")
	for k := range s.BalanceDaily {
		if idx := strings.LastIndexByte(k, '|'); idx > 0 && k[idx+1:] < balCutoff {
			delete(s.BalanceDaily, k)
		}
	}
}

// RecordBalance updates daily prepaid balance spend (only counts drops; top-ups won't skew spend).
func (s *State) RecordBalance(provider string, balCNY float64, now time.Time) (spentToday, spent7d float64) {
	if s.BalanceDaily == nil {
		s.BalanceDaily = make(map[string]model.BalanceDayStat)
	}
	todayStr := now.Format("2006-01-02")
	k := provider + "|" + todayStr
	cur, ok := s.BalanceDaily[k]
	if !ok {
		cur = model.BalanceDayStat{StartCNY: balCNY, LatestCNY: balCNY, SpentCNY: 0}
	} else {
		if balCNY < cur.LatestCNY {
			cur.SpentCNY += cur.LatestCNY - balCNY
		}
		cur.LatestCNY = balCNY
	}
	cur.SpentCNY = float64(int64(cur.SpentCNY*100+0.5)) / 100.0
	s.BalanceDaily[k] = cur
	spentToday = cur.SpentCNY

	cutoff7 := now.AddDate(0, 0, -6).Format("2006-01-02")
	prefix := provider + "|"
	for bk, bv := range s.BalanceDaily {
		if strings.HasPrefix(bk, prefix) && bk[len(prefix):] >= cutoff7 {
			spent7d += bv.SpentCNY
		}
	}
	spent7d = float64(int64(spent7d*100+0.5)) / 100.0
	return spentToday, spent7d
}

// RecordNodeProbe updates the hourly health bucket for a Surge node.
func (s *State) RecordNodeProbe(node, level string, now time.Time) {
	if s.NodeHours == nil {
		s.NodeHours = make(map[string]map[string]model.NodeHourStat)
	}
	if s.NodeHours[node] == nil {
		s.NodeHours[node] = make(map[string]model.NodeHourStat)
	}
	hk := now.Format("2006-01-02T15")
	cur := s.NodeHours[node][hk]
	switch level {
	case "green":
		cur.Green++
	case "orange":
		cur.Orange++
	default:
		cur.Red++
	}
	s.NodeHours[node][hk] = cur
}

// BuildNode24hHeatmap returns a 24-char string for hours 00..23 ('g'=绿稳,'o'=黄抖,'r'=红断,'.'=未采集) and uptime % (nil if no probes).
func (s *State) BuildNode24hHeatmap(node string, now time.Time) (slots string, uptimePct *float64) {
	buf := make([]byte, 24)
	for i := range buf {
		buf[i] = '.'
	}
	hours := s.NodeHours[node]
	if len(hours) == 0 {
		return string(buf), nil
	}
	todayPrefix := now.Format("2006-01-02")
	yesterdayPrefix := now.AddDate(0, 0, -1).Format("2006-01-02")
	curHour := now.Hour()
	var totalOK, totalAll int
	for h := 0; h < 24; h++ {
		prefix := todayPrefix
		if h > curHour {
			prefix = yesterdayPrefix
		}
		hk := fmt.Sprintf("%sT%02d", prefix, h)
		st, ok := hours[hk]
		if !ok {
			continue
		}
		cnt := st.Green + st.Orange + st.Red
		if cnt == 0 {
			continue
		}
		totalAll += cnt
		totalOK += st.Green + st.Orange
		switch {
		case st.Red > 0 && st.Red*2 >= cnt:
			buf[h] = 'r'
		case st.Red > 0 || st.Orange > 0:
			buf[h] = 'o'
		default:
			buf[h] = 'g'
		}
	}
	if totalAll > 0 {
		v := float64(int64(float64(totalOK)*10000.0/float64(totalAll)+0.5)) / 100.0
		uptimePct = &v
	}
	return string(buf), uptimePct
}

func pruneClaudeSeen(fc *FileCursor, keep int) {
	type kv struct {
		k   string
		seq int64
	}
	items := make([]kv, 0, len(fc.ClaudeSeen))
	for k, v := range fc.ClaudeSeen {
		items = append(items, kv{k: k, seq: v.Seq})
	}
	sort.Slice(items, func(i, j int) bool {
		if items[i].seq != items[j].seq {
			return items[i].seq > items[j].seq
		}
		return items[i].k > items[j].k
	})
	next := make(map[string]claudePrev, keep)
	for i := 0; i < keep && i < len(items); i++ {
		k := items[i].k
		next[k] = fc.ClaudeSeen[k]
	}
	fc.ClaudeSeen = next
}

func pruneStringSet(m map[string]struct{}, keep int) {
	keys := make([]string, 0, len(m))
	for k := range m {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	if len(keys) <= keep {
		return
	}
	drop := len(keys) - keep
	for i := 0; i < drop; i++ {
		delete(m, keys[i])
	}
}

// Save atomically persists state.json with fsync + parent dir sync and maintains a .bak checkpoint.
func (s *State) Save(path string) error {
	s.Compact(time.Now())
	b, err := json.Marshal(s)
	if err != nil {
		return err
	}
	if oldBytes, err := os.ReadFile(path); err == nil && len(oldBytes) > 2 {
		_ = WriteFileAtomic(path+".bak", oldBytes, 0o600, false)
	}
	return WriteFileAtomic(path, b, 0o600, true)
}

func (s *State) AddBucket(day, tool, mdl string, delta model.TokenBucket) {
	if day == "" {
		day = "unknown"
	}
	if mdl == "" {
		mdl = "unknown"
	}
	k := day + "|" + tool + "|" + mdl
	cur := s.Buckets[k]
	cur.Add(delta)
	s.Buckets[k] = cur
}

func (s *State) SubBucket(day, tool, mdl string, prev model.TokenBucket) {
	k := day + "|" + tool + "|" + mdl
	cur := s.Buckets[k]
	cur.Input -= prev.Input
	cur.Output -= prev.Output
	cur.ReasoningOutput -= prev.ReasoningOutput
	cur.CacheRead -= prev.CacheRead
	cur.CacheWrite -= prev.CacheWrite
	cur.Events -= prev.Events
	if cur.Input < 0 {
		cur.Input = 0
	}
	if cur.Output < 0 {
		cur.Output = 0
	}
	if cur.CacheRead < 0 {
		cur.CacheRead = 0
	}
	if cur.CacheWrite < 0 {
		cur.CacheWrite = 0
	}
	if cur.Events < 0 {
		cur.Events = 0
	}
	s.Buckets[k] = cur
}

func (fc *FileCursor) RecordClaude(reqID, day, mdl string, b model.TokenBucket) (prevKey string, prev model.TokenBucket, existed bool) {
	if fc.ClaudeSeen == nil {
		fc.ClaudeSeen = make(map[string]claudePrev, 16)
	}
	if p, ok := fc.ClaudeSeen[reqID]; ok {
		prevKey, prev, existed = p.Key, p.Bucket, true
	}
	fc.ClaudeSeen[reqID] = claudePrev{Key: day + "|" + mdl, Bucket: b, Seq: time.Now().UnixNano()}
	return
}
