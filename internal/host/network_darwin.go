package host

import (
	"strconv"
	"strings"
	"sync"
	"time"
)

var (
	netMu     sync.Mutex
	prevNetRx uint64
	prevNetTx uint64
	prevNetAt time.Time
)

func readNetBytes() (rx, tx uint64) {
	out := runQuick("/usr/sbin/netstat", "-ibn")
	for _, line := range strings.Split(out, "\n") {
		f := strings.Fields(line)
		if len(f) < 10 {
			continue
		}
		if !strings.HasPrefix(f[0], "en") || !strings.HasPrefix(f[2], "<Link#") {
			continue
		}
		ib, err1 := strconv.ParseUint(f[len(f)-5], 10, 64)
		ob, err2 := strconv.ParseUint(f[len(f)-2], 10, 64)
		if err1 == nil && err2 == nil {
			rx += ib
			tx += ob
		}
	}
	return rx, tx
}

func readNetSpeedKBps() (rxKBps, txKBps float64) {
	netMu.Lock()
	defer netMu.Unlock()
	now := time.Now()
	rx, tx := readNetBytes()
	if prevNetAt.IsZero() {
		prevNetRx, prevNetTx, prevNetAt = rx, tx, now
		time.Sleep(500 * time.Millisecond)
		now = time.Now()
		rx, tx = readNetBytes()
	}
	dt := now.Sub(prevNetAt).Seconds()
	if dt > 0.05 && rx >= prevNetRx && tx >= prevNetTx {
		rxKBps = float64(rx-prevNetRx) / 1024.0 / dt
		txKBps = float64(tx-prevNetTx) / 1024.0 / dt
	}
	prevNetRx, prevNetTx, prevNetAt = rx, tx, now
	return rxKBps, txKBps
}
