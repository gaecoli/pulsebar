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
	collector.RegisterLineProvider(CopilotProvider{})
}

type CopilotProvider struct{}

func (CopilotProvider) Name() string        { return "copilot" }
func (CopilotProvider) DedupeLabel() string { return "copilot:eventId" }

func (CopilotProvider) Targets(home string) []collector.ScanTarget {
	return []collector.ScanTarget{
		{Root: filepath.Join(home, ".copilot", "session-state"), Suffix: ".jsonl"},
	}
}

type copilotEntry struct {
	ID        string `json:"id"`
	Type      string `json:"type"`
	Timestamp string `json:"timestamp"`
	Data      struct {
		Model            string `json:"model"`
		CurrentModel     string `json:"currentModel"`
		InputTokens      int64  `json:"inputTokens"`
		OutputTokens     int64  `json:"outputTokens"`
		CacheReadTokens  int64  `json:"cacheReadTokens"`
		CacheWriteTokens int64  `json:"cacheWriteTokens"`
		ModelMetrics     map[string]struct {
			Usage struct {
				InputTokens      int64 `json:"inputTokens"`
				OutputTokens     int64 `json:"outputTokens"`
				CacheReadTokens  int64 `json:"cacheReadTokens"`
				CacheWriteTokens int64 `json:"cacheWriteTokens"`
			} `json:"usage"`
		} `json:"modelMetrics"`
	} `json:"data"`
}

func (CopilotProvider) ParseLine(line []byte, fc *cursor.FileCursor, st *cursor.State) {
	if !bytes.Contains(line, []byte("usage")) && !bytes.Contains(line, []byte("modelMetrics")) {
		return
	}
	var rec copilotEntry
	if err := json.Unmarshal(line, &rec); err != nil {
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
	day := collector.ISODay(rec.Timestamp)
	if rec.Type == "assistant.usage" {
		if rec.Data.InputTokens == 0 && rec.Data.OutputTokens == 0 && rec.Data.CacheReadTokens == 0 && rec.Data.CacheWriteTokens == 0 {
			return
		}
		mdl := rec.Data.Model
		if mdl == "" {
			mdl = "copilot-default"
		}
		st.AddBucket(day, "copilot", mdl, model.TokenBucket{
			Input:      rec.Data.InputTokens,
			Output:     rec.Data.OutputTokens,
			CacheRead:  rec.Data.CacheReadTokens,
			CacheWrite: rec.Data.CacheWriteTokens,
			Events:     1,
		})
		return
	}
	if rec.Type == "session.shutdown" && len(rec.Data.ModelMetrics) > 0 {
		for mdl, m := range rec.Data.ModelMetrics {
			u := m.Usage
			if u.InputTokens == 0 && u.OutputTokens == 0 && u.CacheReadTokens == 0 && u.CacheWriteTokens == 0 {
				continue
			}
			st.AddBucket(day, "copilot", mdl, model.TokenBucket{
				Input:      u.InputTokens,
				Output:     u.OutputTokens,
				CacheRead:  u.CacheReadTokens,
				CacheWrite: u.CacheWriteTokens,
				Events:     1,
			})
		}
	}
}
