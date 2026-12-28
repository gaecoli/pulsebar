package host

import (
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"
)

var (
	reIdle   = regexp.MustCompile(`"HIDIdleTime"\s*=\s*(\d+)`)
	reCurCap = regexp.MustCompile(`"CurrentCapacity"\s*=\s*(\d+)`)
	reMaxCap = regexp.MustCompile(`"AppleRawMaxCapacity"\s*=\s*(\d+)`)
	reDesign = regexp.MustCompile(`"DesignCapacity"\s*=\s*(\d+)`)
	reCycles = regexp.MustCompile(`"CycleCount"\s*=\s*(\d+)`)

	batMu               sync.Mutex
	batCheckedOnce      bool
	batDesktopNoBattery bool
	batLastAt           time.Time
	batCachedPct        = -1
	batCachedCharging   bool
	batCachedHealth     = -1
	batCachedCycles     = -1
)

func readScreenLocked() bool {
	out := runQuick("/usr/sbin/ioreg", "-n", "Root", "-d1", "-a")
	idx := strings.Index(out, "CGSSessionScreenIsLocked")
	if idx < 0 {
		return false
	}
	seg := out[idx:]
	if len(seg) > 120 {
		seg = seg[:120]
	}
	return strings.Contains(seg, "<true/>")
}

func readIdleSeconds() int64 {
	out := runQuick("/usr/sbin/ioreg", "-c", "IOHIDSystem", "-d", "4")
	m := reIdle.FindStringSubmatch(out)
	if len(m) < 2 {
		return 0
	}
	ns, err := strconv.ParseInt(m[1], 10, 64)
	if err != nil {
		return 0
	}
	return ns / 1_000_000_000
}

// IsOnBattery returns true only for laptops currently unplugged (cached, zero subprocesses).
func IsOnBattery() bool {
	batMu.Lock()
	defer batMu.Unlock()
	return batCheckedOnce && !batDesktopNoBattery && batCachedPct >= 0 && !batCachedCharging
}

// readBattery permanently skips desktop Macs after first check and caches laptop battery for 3 minutes.
func readBattery() (pct int, charging bool, healthPct int, cycles int) {
	batMu.Lock()
	if batDesktopNoBattery {
		batMu.Unlock()
		return -1, false, -1, -1
	}
	if batCheckedOnce && time.Since(batLastAt) < 3*time.Minute {
		p, ch, h, cy := batCachedPct, batCachedCharging, batCachedHealth, batCachedCycles
		batMu.Unlock()
		return p, ch, h, cy
	}
	batMu.Unlock()

	pct, healthPct, cycles = -1, -1, -1
	ioOut := runQuick("/usr/sbin/ioreg", "-r", "-c", "AppleSmartBattery", "-d", "1")
	if ioOut == "" || !strings.Contains(ioOut, "CurrentCapacity") {
		batMu.Lock()
		batCheckedOnce = true
		batDesktopNoBattery = true
		batMu.Unlock()
		return -1, false, -1, -1
	}
	if m := reCurCap.FindStringSubmatch(ioOut); len(m) == 2 {
		if v, err := strconv.Atoi(m[1]); err == nil {
			pct = v
		}
	}
	if strings.Contains(ioOut, `"ExternalConnected" = Yes`) || strings.Contains(ioOut, `"IsCharging" = Yes`) {
		charging = true
	}
	if m := reCycles.FindStringSubmatch(ioOut); len(m) == 2 {
		cycles, _ = strconv.Atoi(m[1])
	}
	mMax := reMaxCap.FindStringSubmatch(ioOut)
	mDes := reDesign.FindStringSubmatch(ioOut)
	if len(mMax) == 2 && len(mDes) == 2 {
		mx, _ := strconv.ParseFloat(mMax[1], 64)
		ds, _ := strconv.ParseFloat(mDes[1], 64)
		if ds > 0 && mx > 0 {
			healthPct = int(mx*100.0/ds + 0.5)
		}
	}
	batMu.Lock()
	batCheckedOnce = true
	batLastAt = time.Now()
	batCachedPct, batCachedCharging, batCachedHealth, batCachedCycles = pct, charging, healthPct, cycles
	batMu.Unlock()
	return
}
