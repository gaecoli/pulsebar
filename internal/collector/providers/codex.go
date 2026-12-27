package providers

import (
	"encoding/json"
	"path/filepath"

	"mac-muse-exporter/internal/collector"
	"mac-muse-exporter/internal/cursor"
	"mac-muse-exporter/internal/model"
)

func init() {
	collector.RegisterLineProvider(CodexProvider{})
}

type CodexProvider struct{}

func (CodexProvider) Name() string        { return "codex" }
func (CodexProvider) DedupeLabel() string { return "codex:last_token_usage+monotonic" }

func (CodexProvider) Targets(home string) []collector.ScanTarget {
	return []collector.ScanTarget{
		{Root: filepath.Join(home, ".codex", "sessions"), Suffix: ".jsonl"},
		{Root: filepath.Join(home, ".codex", "archived_sessions"), Suffix: ".jsonl"},
	}
}

type codexEntry struct {
	Timestamp string `json:"timestamp"`
	Type      string `json:"type"`
	Payload   struct {
		Type  string `json:"type"`
		Model string `json:"model"`
		Info  *struct {
			TotalTokenUsage *struct {
				TotalTokens int64 `json:"total_tokens"`
			} `json:"total_token_usage"`
			LastTokenUsage *struct {
				InputTokens           int64 `json:"input_tokens"`
				CachedInputTokens     int64 `json:"cached_input_tokens"`
				CacheWriteInputTokens int64 `json:"cache_write_input_tokens"`
				OutputTokens          int64 `json:"output_tokens"`
				ReasoningOutputTokens int64 `json:"reasoning_output_tokens"`
				TotalTokens           int64 `json:"total_tokens"`
			} `json:"last_token_usage"`
		} `json:"info"`
	} `json:"payload"`
}

func (CodexProvider) ParseLine(line []byte, fc *cursor.FileCursor, st *cursor.State) {
	var rec codexEntry
	if err := json.Unmarshal(line, &rec); err != nil {
		return
	}
	if rec.Payload.Model != "" {
		fc.LastModel = rec.Payload.Model
	}
	if rec.Type != "event_msg" || rec.Payload.Type != "token_count" || rec.Payload.Info == nil || rec.Payload.Info.LastTokenUsage == nil {
		return
	}
	if rec.Payload.Info.TotalTokenUsage != nil {
		tot := rec.Payload.Info.TotalTokenUsage.TotalTokens
		if tot > 0 && tot <= fc.CodexLastTotal {
			return
		}
		if tot > fc.CodexLastTotal {
			fc.CodexLastTotal = tot
		}
	}
	u := rec.Payload.Info.LastTokenUsage
	uncachedInput := u.InputTokens
	if u.CachedInputTokens > 0 && uncachedInput >= u.CachedInputTokens {
		uncachedInput -= u.CachedInputTokens
	}
	if uncachedInput == 0 && u.OutputTokens == 0 && u.CachedInputTokens == 0 && u.CacheWriteInputTokens == 0 {
		if u.TotalTokens == 0 {
			return
		}
		uncachedInput = u.TotalTokens
	}
	mdl := fc.LastModel
	if mdl == "" {
		mdl = "codex-default"
	}
	st.AddBucket(collector.ISODay(rec.Timestamp), "codex", mdl, model.TokenBucket{
		Input:           uncachedInput,
		Output:          u.OutputTokens,
		ReasoningOutput: u.ReasoningOutputTokens,
		CacheRead:       u.CachedInputTokens,
		CacheWrite:      u.CacheWriteInputTokens,
		Events:          1,
	})
}
