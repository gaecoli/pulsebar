package providers

import (
	"bytes"
	"encoding/json"
	"path/filepath"
	"time"

	"mac-muse-exporter/internal/collector"
	"mac-muse-exporter/internal/cursor"
	"mac-muse-exporter/internal/model"
)

func init() {
	collector.RegisterLineProvider(MuseProvider{})
}

type MuseProvider struct{}

func (MuseProvider) Name() string        { return "muse" }
func (MuseProvider) DedupeLabel() string { return "muse:eventId" }

func (MuseProvider) Targets(home string) []collector.ScanTarget {
	return []collector.ScanTarget{
		{Root: filepath.Join(home, ".local", "share", "muse", "sessions"), Suffix: ".jsonl"},
	}
}

type museEntry struct {
	ID          string `json:"id"`
	RecordedAt  int64  `json:"recorded_at"`
	PayloadType string `json:"payload_type"`
	Payload     struct {
		Event struct {
			Kind   string `json:"kind"`
			Record struct {
				Model    string `json:"model"`
				Quantity struct {
					InputTokens  int64 `json:"input_tokens"`
					OutputTokens int64 `json:"output_tokens"`
					CachedTokens int64 `json:"cached_tokens"`
				} `json:"quantity"`
			} `json:"record"`
		} `json:"event"`
	} `json:"payload"`
}

func (MuseProvider) ParseLine(line []byte, fc *cursor.FileCursor, st *cursor.State) {
	if !bytes.Contains(line, []byte("goal_usage_attribution")) {
		return
	}
	var rec museEntry
	if err := json.Unmarshal(line, &rec); err != nil {
		return
	}
	if rec.Payload.Event.Kind != "goal_usage_attribution" {
		return
	}
	q := rec.Payload.Event.Record.Quantity
	if q.InputTokens == 0 && q.OutputTokens == 0 && q.CachedTokens == 0 {
		return
	}
	if rec.ID != "" {
		if fc.MuseSeenIDs == nil {
			fc.MuseSeenIDs = make(map[string]struct{}, 32)
		}
		if _, dup := fc.MuseSeenIDs[rec.ID]; dup {
			return
		}
		fc.MuseSeenIDs[rec.ID] = struct{}{}
	}
	day := "unknown"
	if rec.RecordedAt > 1e14 {
		day = time.UnixMicro(rec.RecordedAt).Local().Format("2006-01-02")
	} else if rec.RecordedAt > 1e11 {
		day = time.UnixMilli(rec.RecordedAt).Local().Format("2006-01-02")
	} else if rec.RecordedAt > 0 {
		day = time.Unix(rec.RecordedAt, 0).Local().Format("2006-01-02")
	}
	mdl := rec.Payload.Event.Record.Model
	if mdl == "" {
		mdl = "muse-meta"
	}
	st.AddBucket(day, "muse", mdl, model.TokenBucket{
		Input:     q.InputTokens,
		Output:    q.OutputTokens,
		CacheRead: q.CachedTokens,
		Events:    1,
	})
}
