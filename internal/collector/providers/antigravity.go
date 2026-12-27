package providers

import (
	"bytes"
	"encoding/json"
	"path/filepath"
	"strconv"
	"strings"

	"mac-muse-exporter/internal/collector"
	"mac-muse-exporter/internal/cursor"
	"mac-muse-exporter/internal/model"
)

func init() {
	collector.RegisterLineProvider(AntigravityProvider{})
}

type AntigravityProvider struct{}

func (AntigravityProvider) Name() string        { return "antigravity" }
func (AntigravityProvider) DedupeLabel() string { return "antigravity:step_index" }

func (AntigravityProvider) Targets(home string) []collector.ScanTarget {
	return []collector.ScanTarget{
		{Root: filepath.Join(home, ".gemini", "antigravity-cli", "brain"), Suffix: "transcript.jsonl"},
		{Root: filepath.Join(home, ".gemini", "antigravity", "brain"), Suffix: "transcript.jsonl"},
		{Root: filepath.Join(home, "Library", "Application Support", "orca", "agy-sessions"), Suffix: "transcript.jsonl"},
	}
}

type antigravityEntry struct {
	StepIndex        int    `json:"step_index"`
	Source           string `json:"source"`
	Status           string `json:"status"`
	CreatedAt        string `json:"created_at"`
	Model            string `json:"model"`
	InputTokens      int64  `json:"input_tokens"`
	OutputTokens     int64  `json:"output_tokens"`
	CacheReadTokens  int64  `json:"cache_read_tokens"`
	CacheWriteTokens int64  `json:"cache_write_tokens"`
}

func (AntigravityProvider) ParseLine(line []byte, fc *cursor.FileCursor, st *cursor.State) {
	if !bytes.Contains(line, []byte(`"MODEL"`)) {
		return
	}
	var rec antigravityEntry
	if err := json.Unmarshal(line, &rec); err != nil || rec.Source != "MODEL" {
		return
	}
	if rec.InputTokens == 0 && rec.OutputTokens == 0 && rec.CacheReadTokens == 0 && rec.CacheWriteTokens == 0 {
		return
	}
	day := collector.ISODay(rec.CreatedAt)
	mdl := rec.Model
	if mdl == "" {
		mdl = "antigravity-default"
	}
	b := model.TokenBucket{
		Input:      rec.InputTokens,
		Output:     rec.OutputTokens,
		CacheRead:  rec.CacheReadTokens,
		CacheWrite: rec.CacheWriteTokens,
		Events:     1,
	}
	stepKey := "step:" + strconv.Itoa(rec.StepIndex)
	if prevKey, prev, existed := fc.RecordClaude(stepKey, day, mdl, b); existed {
		parts := strings.SplitN(prevKey, "|", 2)
		if len(parts) == 2 {
			st.SubBucket(parts[0], "antigravity", parts[1], prev)
		}
	}
	st.AddBucket(day, "antigravity", mdl, b)
}
