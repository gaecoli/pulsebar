package providers

import (
	"testing"

	"mac-muse-exporter/internal/collector"
	"mac-muse-exporter/internal/cursor"
)

func TestProvidersRegistered(t *testing.T) {
	if got := len(collector.AllLineProviders()); got < 5 {
		t.Fatalf("expected >=5 line providers, got %d", got)
	}
	if got := len(collector.AllDBProviders()); got < 1 {
		t.Fatalf("expected >=1 DB providers, got %d", got)
	}
}

func TestAntigravityDedupe(t *testing.T) {
	st := cursor.NewState()
	fc := &cursor.FileCursor{}
	p := AntigravityProvider{}

	// Step 1 running then done (must replace, not double-count)
	p.ParseLine([]byte(`{"step_index":1,"source":"MODEL","status":"RUNNING","created_at":"2026-12-26T08:00:00Z","model":"gemini-4-neon-high","input_tokens":100,"output_tokens":10,"cache_read_tokens":500}`), fc, st)
	p.ParseLine([]byte(`{"step_index":1,"source":"MODEL","status":"DONE","created_at":"2026-12-26T08:00:01Z","model":"gemini-4-neon-high","input_tokens":100,"output_tokens":45,"cache_read_tokens":500}`), fc, st)

	b := st.Buckets["2026-12-26|antigravity|gemini-4-neon-high"]
	if b.Input != 100 || b.Output != 45 || b.CacheRead != 500 || b.Events != 1 {
		t.Fatalf("unexpected deduped bucket: %+v", b)
	}
}

func TestClaudeDedupe(t *testing.T) {
	st := cursor.NewState()
	fc := &cursor.FileCursor{}
	p := ClaudeProvider{}

	p.ParseLine([]byte(`{"type":"assistant","timestamp":"2026-12-26T08:00:00Z","requestId":"req_1","message":{"id":"msg_1","model":"claude-sonnet-4-5","usage":{"input_tokens":50,"output_tokens":20,"cache_read_input_tokens":1000}}}`), fc, st)
	p.ParseLine([]byte(`{"type":"assistant","timestamp":"2026-12-26T08:00:01Z","requestId":"req_1","message":{"id":"msg_1","model":"claude-sonnet-4-5","usage":{"input_tokens":50,"output_tokens":80,"cache_read_input_tokens":1000}}}`), fc, st)

	b := st.Buckets["2026-12-26|claude|claude-sonnet-4-5"]
	if b.Output != 80 || b.Events != 1 {
		t.Fatalf("unexpected claude bucket: %+v", b)
	}
}

func TestCodexMonotonicDedupe(t *testing.T) {
	st := cursor.NewState()
	fc := &cursor.FileCursor{}
	p := CodexProvider{}

	p.ParseLine([]byte(`{"timestamp":"2026-12-26T08:00:00Z","type":"event_msg","payload":{"type":"token_count","model":"gpt-5-codex","info":{"total_token_usage":{"total_tokens":1000},"last_token_usage":{"input_tokens":800,"cached_input_tokens":600,"output_tokens":200}}}}`), fc, st)
	// Duplicate heartbeat with same cumulative total_tokens=1000 must be ignored
	p.ParseLine([]byte(`{"timestamp":"2026-12-26T08:00:02Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":1000},"last_token_usage":{"input_tokens":800,"cached_input_tokens":600,"output_tokens":200}}}}`), fc, st)

	b := st.Buckets["2026-12-26|codex|gpt-5-codex"]
	if b.Input != 200 || b.CacheRead != 600 || b.Output != 200 || b.Events != 1 {
		t.Fatalf("unexpected codex bucket: %+v", b)
	}
}
