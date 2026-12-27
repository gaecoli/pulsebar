//go:build darwin

package watcher

import (
	"context"
	"sync"
	"syscall"
	"time"
)

const (
	oEvtOnly = 0x8000 // macOS O_EVTONLY: watch vnode events without blocking unmount/deletion
	maxFDs   = 64
)

// KqueueWatcher monitors active AI log files and directories with zero CGO / external deps.
type KqueueWatcher struct {
	kq       int
	mu       sync.Mutex
	watched  map[string]int // path -> fd
	fdToPath map[int]string // fd -> path (for O(1) targeted single-file scans)
	debounce time.Duration
}

func New(debounce time.Duration) (*KqueueWatcher, error) {
	kq, err := syscall.Kqueue()
	if err != nil {
		return nil, err
	}
	if debounce <= 0 {
		debounce = 400 * time.Millisecond
	}
	return &KqueueWatcher{
		kq:       kq,
		watched:  make(map[string]int),
		fdToPath: make(map[int]string),
		debounce: debounce,
	}, nil
}

// Sync reconciles the watched FD set to match paths (capped at maxFDs, zero FD leak).
func (w *KqueueWatcher) Sync(paths []string) int {
	w.mu.Lock()
	defer w.mu.Unlock()

	desired := make(map[string]struct{}, len(paths))
	for _, p := range paths {
		if len(desired) >= maxFDs {
			break
		}
		desired[p] = struct{}{}
	}

	// Close FDs no longer desired
	for p, fd := range w.watched {
		if _, keep := desired[p]; !keep {
			_ = syscall.Close(fd)
			delete(w.watched, p)
			delete(w.fdToPath, fd)
		}
	}

	// Register newly added paths
	for p := range desired {
		if _, exists := w.watched[p]; exists {
			continue
		}
		fd, err := syscall.Open(p, oEvtOnly|syscall.O_CLOEXEC, 0)
		if err != nil {
			continue
		}
		ev := syscall.Kevent_t{
			Ident:  uint64(fd),
			Filter: syscall.EVFILT_VNODE,
			Flags:  syscall.EV_ADD | syscall.EV_CLEAR,
			Fflags: syscall.NOTE_WRITE | syscall.NOTE_EXTEND | syscall.NOTE_RENAME | syscall.NOTE_DELETE,
		}
		if _, err := syscall.Kevent(w.kq, []syscall.Kevent_t{ev}, nil, nil); err != nil {
			_ = syscall.Close(fd)
			continue
		}
		w.watched[p] = fd
		w.fdToPath[fd] = p
	}
	return len(w.watched)
}

// WatchedCount returns the number of currently watched FDs.
func (w *KqueueWatcher) WatchedCount() int {
	w.mu.Lock()
	defer w.mu.Unlock()
	return len(w.watched)
}

// Run blocks until ctx is cancelled, invoking onChange (debounced) with the exact changed paths.
// Uses infinite kernel sleep (nil timeout) so Idle Wake Ups = 0 when no files change.
func (w *KqueueWatcher) Run(ctx context.Context, onChange func(changedPaths []string)) {
	// Register a user event so ctx cancellation wakes Kevent immediately without polling timeouts.
	const wakeIdent = 0xfeedface
	wakeReg := syscall.Kevent_t{
		Ident:  wakeIdent,
		Filter: syscall.EVFILT_USER,
		Flags:  syscall.EV_ADD | syscall.EV_CLEAR,
	}
	_, _ = syscall.Kevent(w.kq, []syscall.Kevent_t{wakeReg}, nil, nil)

	go func() {
		<-ctx.Done()
		w.mu.Lock()
		kq := w.kq
		w.mu.Unlock()
		if kq >= 0 {
			trigger := syscall.Kevent_t{
				Ident:  wakeIdent,
				Filter: syscall.EVFILT_USER,
				Fflags: syscall.NOTE_TRIGGER,
			}
			_, _ = syscall.Kevent(kq, []syscall.Kevent_t{trigger}, nil, nil)
		}
	}()

	events := make([]syscall.Kevent_t, 16)
	var (
		timerMu sync.Mutex
		timer   *time.Timer
		dirty   = make(map[string]struct{}, 8)
	)
	flush := func() {
		timerMu.Lock()
		paths := make([]string, 0, len(dirty))
		for p := range dirty {
			paths = append(paths, p)
			delete(dirty, p)
		}
		timerMu.Unlock()
		if len(paths) > 0 && ctx.Err() == nil {
			onChange(paths)
		}
	}

	for {
		n, err := syscall.Kevent(w.kq, nil, events, nil)
		if ctx.Err() != nil {
			timerMu.Lock()
			if timer != nil {
				timer.Stop()
			}
			timerMu.Unlock()
			return
		}
		if err != nil {
			if err == syscall.EINTR {
				continue
			}
			return
		}
		if n > 0 {
			gotFile := false
			w.mu.Lock()
			timerMu.Lock()
			for i := 0; i < n; i++ {
				ev := events[i]
				if ev.Filter == syscall.EVFILT_USER {
					continue
				}
				fd := int(ev.Ident)
				if p, ok := w.fdToPath[fd]; ok {
					dirty[p] = struct{}{}
					gotFile = true
					// Immediately evict stale FDs on delete/rename/error instead of waiting for 60s sync
					if ev.Flags&syscall.EV_ERROR != 0 || ev.Fflags&(syscall.NOTE_DELETE|syscall.NOTE_RENAME) != 0 {
						_ = syscall.Close(fd)
						delete(w.fdToPath, fd)
						delete(w.watched, p)
					}
				}
			}
			if gotFile {
				if timer == nil {
					timer = time.AfterFunc(w.debounce, flush)
				} else {
					timer.Reset(w.debounce)
				}
			}
			timerMu.Unlock()
			w.mu.Unlock()
		}
	}
}

// Close releases all watched file descriptors and the kqueue descriptor.
func (w *KqueueWatcher) Close() {
	w.mu.Lock()
	defer w.mu.Unlock()
	for p, fd := range w.watched {
		_ = syscall.Close(fd)
		delete(w.watched, p)
		delete(w.fdToPath, fd)
	}
	if w.kq >= 0 {
		_ = syscall.Close(w.kq)
		w.kq = -1
	}
}
