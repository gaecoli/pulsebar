package host

import (
	"encoding/binary"
	"net"
	"strings"
	"sync"
	"syscall"
	"time"
)

var (
	netMu     sync.Mutex
	prevNetRx uint64
	prevNetTx uint64
	prevNetAt time.Time
)

// readNetBytes reads physical en* interface byte counters directly from Darwin kernel
// sysctl NET_RT_IFLIST2 (~0.03ms, CGO_ENABLED=0, zero netstat subprocess).
func readNetBytes() (rx, tx uint64) {
	rib, err := syscall.RouteRIB(syscall.NET_RT_IFLIST2, 0)
	if err != nil || len(rib) == 0 {
		return 0, 0
	}
	enIdx := make(map[uint16]bool, 8)
	ifaces, _ := net.Interfaces()
	for _, ifi := range ifaces {
		if strings.HasPrefix(ifi.Name, "en") && ifi.Index > 0 {
			enIdx[uint16(ifi.Index)] = true
		}
	}
	// Darwin SDK <net/if.h> if_msghdr2 layout (160B):
	// ifm_msglen: [0:2], ifm_type: [3] (RTM_IFINFO2 = 0x12), ifm_index: [12:14],
	// ifm_data (if_data64 @ offset 32): ifi_ibytes @ 32+64=96, ifi_obytes @ 32+72=104.
	for len(rib) >= 4 {
		msglen := int(binary.LittleEndian.Uint16(rib[0:2]))
		if msglen < 4 || msglen > len(rib) {
			break
		}
		if rib[3] == syscall.RTM_IFINFO2 && msglen >= 112 {
			idx := binary.LittleEndian.Uint16(rib[12:14])
			if enIdx[idx] {
				rx += binary.LittleEndian.Uint64(rib[96:104])
				tx += binary.LittleEndian.Uint64(rib[104:112])
			}
		}
		rib = rib[msglen:]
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
		return 0, 0
	}
	dt := now.Sub(prevNetAt).Seconds()
	if dt > 0.05 && rx >= prevNetRx && tx >= prevNetTx {
		rxKBps = float64(rx-prevNetRx) / 1024.0 / dt
		txKBps = float64(tx-prevNetTx) / 1024.0 / dt
	}
	prevNetRx, prevNetTx, prevNetAt = rx, tx, now
	return rxKBps, txKBps
}
