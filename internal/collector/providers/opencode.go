package providers

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"

	"mac-muse-exporter/internal/collector"
	"mac-muse-exporter/internal/cursor"
	"mac-muse-exporter/internal/model"
)

func init() {
	collector.RegisterDBProvider(OpenCodeProvider{})
}

type OpenCodeProvider struct{}

func (OpenCodeProvider) Name() string        { return "opencode" }
func (OpenCodeProvider) DedupeLabel() string { return "opencode:sqlite-rowid" }

type opencodeMsgData struct {
	ModelID string `json:"modelID"`
	Model   string `json:"model"`
	Tokens  *struct {
		Input     int64 `json:"input"`
		Output    int64 `json:"output"`
		Reasoning int64 `json:"reasoning"`
		Cache     struct {
			Read  int64 `json:"read"`
			Write int64 `json:"write"`
		} `json:"cache"`
	} `json:"tokens"`
}

var (
	ocMu       sync.Mutex
	ocLastMtim int64
)

func (OpenCodeProvider) Scan(home string, st *cursor.State) bool {
	dbPath := filepath.Join(home, ".local", "share", "opencode", "opencode.db")
	info, err := os.Stat(dbPath)
	if err != nil {
		return false
	}
	mtim := info.ModTime().UnixNano()
	ocMu.Lock()
	if mtim == ocLastMtim {
		ocMu.Unlock()
		return false // Fast path: zero sqlite3 subprocess when DB unchanged
	}
	ocLastMtim = mtim
	ocMu.Unlock()
	lastRow := st.SQLiteRowIDs[dbPath]
	ctx, cancel := context.WithTimeout(context.Background(), 4*time.Second)
	defer cancel()

	query := "SELECT rowid, time_created, data FROM session_message WHERE rowid > " +
		strconv.FormatInt(lastRow, 10) + " AND data LIKE '%tokens%' ORDER BY rowid ASC LIMIT 2000;"
	cmd := exec.CommandContext(ctx, "/usr/bin/sqlite3", "-readonly", "-separator", "\t", dbPath, query)
	out, err := cmd.Output()
	if err != nil || len(out) == 0 {
		return false
	}
	changed := false
	maxRow := lastRow
	scanner := bufio.NewScanner(bytes.NewReader(out))
	scanner.Buffer(make([]byte, 64*1024), 4*1024*1024)
	for scanner.Scan() {
		parts := strings.SplitN(scanner.Text(), "\t", 3)
		if len(parts) != 3 {
			continue
		}
		rid, err := strconv.ParseInt(parts[0], 10, 64)
		if err != nil {
			continue
		}
		if rid > maxRow {
			maxRow = rid
		}
		var d opencodeMsgData
		if err := json.Unmarshal([]byte(parts[2]), &d); err != nil || d.Tokens == nil {
			continue
		}
		t := d.Tokens
		if t.Input == 0 && t.Output == 0 && t.Cache.Read == 0 && t.Cache.Write == 0 {
			continue
		}
		tsVal, _ := strconv.ParseInt(parts[1], 10, 64)
		day := "unknown"
		if tsVal > 1e12 {
			day = time.UnixMilli(tsVal).Local().Format("2006-01-02")
		} else if tsVal > 0 {
			day = time.Unix(tsVal, 0).Local().Format("2006-01-02")
		}
		mdl := d.ModelID
		if mdl == "" {
			mdl = d.Model
		}
		if mdl == "" {
			mdl = "opencode-default"
		}
		st.AddBucket(day, "opencode", mdl, model.TokenBucket{
			Input:           t.Input,
			Output:          t.Output,
			ReasoningOutput: t.Reasoning,
			CacheRead:       t.Cache.Read,
			CacheWrite:      t.Cache.Write,
			Events:          1,
		})
		changed = true
	}
	if maxRow > lastRow {
		st.SQLiteRowIDs[dbPath] = maxRow
		changed = true
	}
	return changed
}
