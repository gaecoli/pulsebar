package providers

import (
	"bytes"
	"encoding/json"
	"path/filepath"

	"mac-muse-exporter/internal/collector"
	"mac-muse-exporter/internal/cursor"
	"mac-muse-exporter/internal/model"
)

func init() {
	collector.RegisterLineProvider(DeepSeekProvider{})
}

type DeepSeekProvider struct{}

func (DeepSeekProvider) Name() string        { return "deepseek" }
func (DeepSeekProvider) DedupeLabel() string { return "deepseek:eventId" }

func (DeepSeekProvider) Targets(home string) []collector.ScanTarget {
	return []collector.ScanTarget{
		{Root: filepath.Join(home, ".dsh", "sessions"), Suffix: ".jsonl"},
		{Root: filepath.Join(home, ".local", "share", "dsh", "sessions"), Suffix: ".jsonl"},
		{Root: filepath.Join(home, ".deepseek", "sessions"), Suffix: ".jsonl"},
	}
}

type deepseekEntry struct {
	ID        string `json:"id"`
	Timestamp string `json:"timestamp"`
	CreatedAt string `json:"created_at"`
	Model     string `json:"model"`
	Usage     *struct {
		PromptTokens          int64 `json:"prompt_tokens"`
		CompletionTokens      int64 `json:"completion_tokens"`
		PromptCacheHitTokens  int64 `json:"prompt_cache_hit_tokens"`
		PromptCacheMissTokens int64 `json:"prompt_cache_miss_tokens"`
		InputTokens           int64 `json:"input_tokens"`
		OutputTokens          int64 `json:"output_tokens"`
	} `json:"usage"`
}

func (DeepSeekProvider) ParseLine(line []byte, fc *cursor.FileCursor, st *cursor.State) {
	if !bytes.Contains(line, []byte("usage")) {
		return
	}
	var rec deepseekEntry
	if err := json.Unmarshal(line, &rec); err != nil || rec.Usage == nil {
		return
	}
	u := rec.Usage
	inTok := u.PromptCacheMissTokens
	cacheRead := u.PromptCacheHitTokens
	if inTok == 0 {
		if u.InputTokens > 0 {
			inTok = u.InputTokens
		} else if u.PromptTokens >= cacheRead {
			inTok = u.PromptTokens - cacheRead
		} else {
			inTok = u.PromptTokens
		}
	}
	outTok := u.CompletionTokens
	if outTok == 0 {
		outTok = u.OutputTokens
	}
	if inTok == 0 && outTok == 0 && cacheRead == 0 {
		return
	}
	if rec.ID != "" {
		if fc.MuseSeenIDs == nil {
			fc.MuseSeenIDs = make(map[string]struct{}, 16)
		}
		if _, dup := fc.MuseSeenIDs[rec.ID]; dup {
			return
		}
		fc.MuseSeenIDs[rec.ID] = struct{}{}
	}
	ts := rec.Timestamp
	if ts == "" {
		ts = rec.CreatedAt
	}
	mdl := rec.Model
	if mdl == "" {
		mdl = "deepseek-chat"
	}
	st.AddBucket(collector.ISODay(ts), "deepseek", mdl, model.TokenBucket{
		Input:     inTok,
		Output:    outTok,
		CacheRead: cacheRead,
		Events:    1,
	})
}
