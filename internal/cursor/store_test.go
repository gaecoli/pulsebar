package cursor

import (
	"fmt"
	"os"
	"path/filepath"
	"testing"
	"time"

	"mac-muse-exporter/internal/model"
)

func TestBackupRecoveryOnCorruptState(t *testing.T) {
	dir := t.TempDir()
	stPath := filepath.Join(dir, "state.json")

	st := NewState()
	st.AddBucket("2026-12-26", "antigravity", "gemini-4-neon-medium", model.TokenBucket{
		Input: 1000, Output: 200, CacheRead: 5000, Events: 1,
	})
	if err := st.Save(stPath); err != nil {
		t.Fatal(err)
	}
	// Second save creates state.json.bak from the first valid checkpoint
	st.AddBucket("2026-12-26", "antigravity", "gemini-4-neon-medium", model.TokenBucket{
		Input: 500, Output: 100, CacheRead: 2000, Events: 1,
	})
	if err := st.Save(stPath); err != nil {
		t.Fatal(err)
	}

	// Simulate crash corruption of primary state.json
	if err := os.WriteFile(stPath, []byte("{corrupt-json"), 0o600); err != nil {
		t.Fatal(err)
	}

	recovered, err := Load(stPath)
	if err != nil {
		t.Fatal(err)
	}
	b := recovered.Buckets["2026-12-26|antigravity|gemini-4-neon-medium"]
	if b.Input != 1000 || b.Output != 200 || b.Events != 1 {
		t.Fatalf("expected backup recovery of first checkpoint, got %+v", b)
	}
}

func TestSingleInstanceLock(t *testing.T) {
	lockPath := filepath.Join(t.TempDir(), "exporter.lock")
	l1, err := AcquireInstanceLock(lockPath)
	if err != nil {
		t.Fatalf("first lock failed: %v", err)
	}
	defer l1.Release()

	if _, err := AcquireInstanceLock(lockPath); err == nil {
		t.Fatalf("expected second concurrent lock to fail")
	}
	l1.Release()

	l2, err := AcquireInstanceLock(lockPath)
	if err != nil {
		t.Fatalf("lock after release failed: %v", err)
	}
	l2.Release()
}

func TestWriteFileAtomicRefusesSymlink(t *testing.T) {
	dir := t.TempDir()
	realFile := filepath.Join(dir, "real.txt")
	linkFile := filepath.Join(dir, "link.json")
	if err := os.WriteFile(realFile, []byte("keep"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(realFile, linkFile); err != nil {
		t.Fatal(err)
	}
	if err := WriteFileAtomic(linkFile, []byte("overwrite"), 0o600, false); err == nil {
		t.Fatalf("expected WriteFileAtomic to reject symlink target")
	}
}

func TestSlidingWindowDedupPreservesNewest(t *testing.T) {
	dir := t.TempDir()
	f := filepath.Join(dir, "active.jsonl")
	_ = os.WriteFile(f, []byte("x\n"), 0o600)

	st := NewState()
	fc := &FileCursor{}
	st.Files[f] = fc
	for i := 0; i < 2100; i++ {
		fc.RecordClaude(fmt.Sprintf("req_%04d", i), "2026-12-26", "claude", model.TokenBucket{Input: 1, Events: 1})
	}
	st.Compact(time.Now())
	if len(fc.ClaudeSeen) != 500 {
		t.Fatalf("expected 500 newest entries retained, got %d", len(fc.ClaudeSeen))
	}
	if _, ok := fc.ClaudeSeen["req_2099"]; !ok {
		t.Fatalf("expected newest entry req_2099 to be retained after sliding-window compaction")
	}
}

func TestRecordBalanceTopUpImmune(t *testing.T) {
	st := NewState()
	now := time.Date(2026, 12, 27, 15, 0, 0, 0, time.Local)
	// Start at 17.34 -> spend 0.23 -> top up +50.00 -> spend 0.50 => total spend must be 0.73!
	st.RecordBalance("deepseek", 17.34, now)
	st.RecordBalance("deepseek", 17.11, now)
	st.RecordBalance("deepseek", 67.11, now)
	today, d7 := st.RecordBalance("deepseek", 66.61, now)
	if today != 0.73 || d7 != 0.73 {
		t.Fatalf("expected 0.73 spend immune to top-up, got today=%.2f d7=%.2f", today, d7)
	}
}
