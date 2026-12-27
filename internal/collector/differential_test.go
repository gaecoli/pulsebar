package collector_test

import (
	"os"
	"path/filepath"
	"testing"

	"mac-muse-exporter/internal/collector"
	_ "mac-muse-exporter/internal/collector/providers"
)

// TestDifferentialStreamingAndRotation proves that arbitrary partial byte-chunk streaming writes,
// incomplete trailing JSONL records, streaming revisions (RUNNING->DONE), and inode rotation
// produce the exact same token totals as a clean full scan.
func TestDifferentialStreamingAndRotation(t *testing.T) {
	homeFull := t.TempDir()
	homeInc := t.TempDir()

	logRel := filepath.Join(".gemini", "antigravity-cli", "brain", "sess1", ".system_generated", "logs", "transcript.jsonl")
	fullLog := filepath.Join(homeFull, logRel)
	incLog := filepath.Join(homeInc, logRel)
	if err := os.MkdirAll(filepath.Dir(fullLog), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Dir(incLog), 0o700); err != nil {
		t.Fatal(err)
	}

	payload := "" +
		`{"step_index":1,"source":"MODEL","status":"RUNNING","created_at":"2026-12-26T08:00:00Z","model":"gemini-4-neon-medium","input_tokens":1000,"output_tokens":10,"cache_read_tokens":5000}` + "\n" +
		`{"step_index":1,"source":"MODEL","status":"DONE","created_at":"2026-12-26T08:00:01Z","model":"gemini-4-neon-medium","input_tokens":1000,"output_tokens":55,"cache_read_tokens":5000}` + "\n" +
		`{"step_index":2,"source":"MODEL","status":"DONE","created_at":"2026-12-26T08:01:00Z","model":"gemini-4-neon-high","input_tokens":2000,"output_tokens":120,"cache_read_tokens":8000,"note":"中文多字节测试"}` + "\n"

	// 1. Reference full scan on complete file
	if err := os.WriteFile(fullLog, []byte(payload), 0o600); err != nil {
		t.Fatal(err)
	}
	engFull, err := collector.NewEngine(homeFull, filepath.Join(homeFull, "state.json"))
	if err != nil {
		t.Fatal(err)
	}
	engFull.ScanIncremental()
	grandFull, _, _, _, _, _ := engFull.BuildRollups()

	// 2. Incremental scan fed in awkward 17-byte partial chunks (splits JSON & UTF-8 mid-character!)
	engInc, err := collector.NewEngine(homeInc, filepath.Join(homeInc, "state.json"))
	if err != nil {
		t.Fatal(err)
	}
	raw := []byte(payload)
	fh, err := os.OpenFile(incLog, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o600)
	if err != nil {
		t.Fatal(err)
	}
	for i := 0; i < len(raw); i += 17 {
		end := i + 17
		if end > len(raw) {
			end = len(raw)
		}
		if _, err := fh.Write(raw[i:end]); err != nil {
			t.Fatal(err)
		}
		engInc.ScanPaths([]string{incLog})
	}
	_ = fh.Close()

	grandInc, _, _, _, _, _ := engInc.BuildRollups()
	if grandFull != grandInc {
		t.Fatalf("differential mismatch!\nfull=%+v\ninc =%+v", grandFull, grandInc)
	}
	if grandInc.Input != 3000 || grandInc.Output != 175 || grandInc.CacheRead != 13000 || grandInc.Events != 2 {
		t.Fatalf("unexpected exact totals: %+v", grandInc)
	}

	// 3. Simulate file rotation (rename old + create new file with new inode at same path)
	if err := os.Rename(incLog, incLog+".old"); err != nil {
		t.Fatal(err)
	}
	newLine := `{"step_index":3,"source":"MODEL","status":"DONE","created_at":"2026-12-26T08:02:00Z","model":"gemini-4-neon-high","input_tokens":500,"output_tokens":25,"cache_read_tokens":1000}` + "\n"
	if err := os.WriteFile(incLog, []byte(newLine), 0o600); err != nil {
		t.Fatal(err)
	}
	engInc.ScanIncremental()
	grandRot, _, _, _, _, _ := engInc.BuildRollups()
	if grandRot.Input != 3500 || grandRot.Output != 200 || grandRot.CacheRead != 14000 || grandRot.Events != 3 {
		t.Fatalf("post-rotation totals wrong: %+v", grandRot)
	}
}

func TestPersistentTimezoneCrossDayBucketing(t *testing.T) {
	// 2026-12-26T16:30:00Z is 2026-12-27 00:30:00 in Asia/Shanghai (+08:00), but 2026-12-26 11:30:00 in America/New_York (-05:00)
	ts := "2026-12-26T16:30:00Z"
	collector.SetTimezone("Asia/Shanghai")
	if got := collector.ISODay(ts); got != "2026-12-27" {
		t.Fatalf("Asia/Shanghai expected 2026-12-27, got %s", got)
	}
	collector.SetTimezone("America/New_York")
	if got := collector.ISODay(ts); got != "2026-12-26" {
		t.Fatalf("America/New_York expected 2026-12-26, got %s", got)
	}
	// Restore local default for other tests
	collector.SetTimezone("Asia/Shanghai")
}
