//go:build darwin

package watcher

import (
	"context"
	"os"
	"path/filepath"
	"sync/atomic"
	"testing"
	"time"
)

func TestKqueueDetectsAppend(t *testing.T) {
	dir := t.TempDir()
	f := filepath.Join(dir, "transcript.jsonl")
	if err := os.WriteFile(f, []byte("{\"step\":1}\n"), 0o600); err != nil {
		t.Fatal(err)
	}

	w, err := New(100 * time.Millisecond)
	if err != nil {
		t.Fatal(err)
	}
	defer w.Close()

	if n := w.Sync([]string{f, dir}); n != 2 {
		t.Fatalf("expected 2 watched fds, got %d", n)
	}

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	var hits atomic.Int32
	done := make(chan struct{})
	go func() {
		defer close(done)
		w.Run(ctx, func(paths []string) {
			if len(paths) > 0 {
				hits.Add(1)
			}
		})
	}()

	time.Sleep(80 * time.Millisecond)
	fh, err := os.OpenFile(f, os.O_APPEND|os.O_WRONLY, 0o600)
	if err != nil {
		t.Fatal(err)
	}
	_, _ = fh.WriteString("{\"step\":2}\n")
	_ = fh.Close()

	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		if hits.Load() > 0 {
			break
		}
		time.Sleep(50 * time.Millisecond)
	}
	cancel()
	<-done

	if hits.Load() == 0 {
		t.Fatalf("expected kqueue watcher to fire on append, got 0 hits")
	}
}
