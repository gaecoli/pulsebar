package providers

import (
	"bytes"
	"encoding/json"
	"path/filepath"
	"strings"

	"mac-muse-exporter/internal/collector"
	"mac-muse-exporter/internal/cursor"
	"mac-muse-exporter/internal/model"
)

func init() {
	collector.RegisterLineProvider(ClaudeProvider{})
}

type ClaudeProvider struct{}

func (ClaudeProvider) Name() string        { return "claude" }
func (ClaudeProvider) DedupeLabel() string { return "claude:requestId" }

func (ClaudeProvider) Targets(home string) []collector.ScanTarget {
	return []collector.ScanTarget{
		{Root: filepath.Join(home, ".claude", "projects"), Suffix: ".jsonl"},
	}
}

type claudeEntry struct {
	Type      string `json:"type"`
	Timestamp string `json:"timestamp"`
	RequestID string `json:"requestId"`
	Message   struct {
		ID    string `json:"id"`
		Model string `json:"model"`
		Usage *struct {
			InputTokens              int64 `json:"input_tokens"`
			OutputTokens             int64 `json:"output_tokens"`
			CacheReadInputTokens     int64 `json:"cache_read_input_tokens"`
			CacheCreationInputTokens int64 `json:"cache_creation_input_tokens"`
		} `json:"usage"`
	} `json:"message"`
}

func (ClaudeProvider) ParseLine(line []byte, fc *cursor.FileCursor, st *cursor.State) {
	if !bytes.Contains(line, []byte(`"assistant"`)) {
		return
	}
	var rec claudeEntry
	if err := json.Unmarshal(line, &rec); err != nil || rec.Type != "assistant" || rec.Message.Usage == nil {
		return
	}
	u := rec.Message.Usage
	if rec.Message.Model == "<synthetic>" && u.InputTokens == 0 && u.OutputTokens == 0 {
		return
	}
	if u.InputTokens == 0 && u.OutputTokens == 0 && u.CacheReadInputTokens == 0 && u.CacheCreationInputTokens == 0 {
		return
	}
	day := collector.ISODay(rec.Timestamp)
	mdl := rec.Message.Model
	if mdl == "" {
		mdl = "claude-unknown"
	}
	b := model.TokenBucket{
		Input:      u.InputTokens,
		Output:     u.OutputTokens,
		CacheRead:  u.CacheReadInputTokens,
		CacheWrite: u.CacheCreationInputTokens,
		Events:     1,
	}
	reqID := rec.RequestID
	if reqID == "" {
		reqID = rec.Message.ID
	}
	if reqID != "" {
		if prevKey, prev, existed := fc.RecordClaude(reqID, day, mdl, b); existed {
			parts := strings.SplitN(prevKey, "|", 2)
			if len(parts) == 2 {
				st.SubBucket(parts[0], "claude", parts[1], prev)
			}
		}
	}
	st.AddBucket(day, "claude", mdl, b)
}
