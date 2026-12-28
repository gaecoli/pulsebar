package host

import (
	"encoding/binary"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

var (
	reLoad     = regexp.MustCompile(`\{\s*([0-9.]+)`)
	reBootSec  = regexp.MustCompile(`sec\s*=\s*(\d+)`)
	rePageSize = regexp.MustCompile(`page size of (\d+) bytes`)

	bootOnce   sync.Once
	bootSecVal int64
	memOnce    sync.Once
	memSizeVal float64
)

func sysctlBytes(name string, size int) ([]byte, bool) {
	s, err := syscall.Sysctl(name)
	if err != nil || len(s) == 0 || len(s) > size {
		return nil, false
	}
	buf := make([]byte, size)
	copy(buf, s)
	return buf, true
}

func readLoad1() float64 {
	// Native Darwin sysctl vm.loadavg (struct loadavg: 3x uint32 + 4B pad + uint64 fscale) — zero subprocess.
	if raw, ok := sysctlBytes("vm.loadavg", 24); ok {
		ld0 := binary.LittleEndian.Uint32(raw[0:4])
		fscale := binary.LittleEndian.Uint64(raw[16:24])
		if fscale > 0 {
			return float64(ld0) / float64(fscale)
		}
	}
	out := runQuick("/usr/sbin/sysctl", "-n", "vm.loadavg")
	if m := reLoad.FindStringSubmatch(out); len(m) >= 2 {
		v, _ := strconv.ParseFloat(m[1], 64)
		return v
	}
	return 0
}

func readUptimeSeconds() int64 {
	bootOnce.Do(func() {
		if raw, ok := sysctlBytes("kern.boottime", 16); ok {
			if sec := int64(binary.LittleEndian.Uint64(raw[0:8])); sec > 1_000_000_000 {
				bootSecVal = sec
				return
			}
		}
		out := runQuick("/usr/sbin/sysctl", "-n", "kern.boottime")
		if m := reBootSec.FindStringSubmatch(out); len(m) >= 2 {
			bootSecVal, _ = strconv.ParseInt(m[1], 10, 64)
		}
	})
	if bootSecVal <= 0 {
		return 0
	}
	return time.Now().Unix() - bootSecVal
}

// readMemory computes macOS Activity Monitor "Memory Used" = App (Anonymous - Purgeable) + Wired + Compressed.
func readMemory() (totalGB, usedPct float64) {
	memOnce.Do(func() {
		if raw, ok := sysctlBytes("hw.memsize", 8); ok {
			if v := binary.LittleEndian.Uint64(raw); v > 0 {
				memSizeVal = float64(v)
				return
			}
		}
		memSizeVal, _ = strconv.ParseFloat(strings.TrimSpace(runQuick("/usr/sbin/sysctl", "-n", "hw.memsize")), 64)
	})
	totalBytes := memSizeVal
	if totalBytes <= 0 {
		return 0, 0
	}
	totalGB = totalBytes / (1024 * 1024 * 1024)

	vm := runQuick("/usr/bin/vm_stat")
	pageSize := float64(16384)
	if m := rePageSize.FindStringSubmatch(vm); len(m) == 2 {
		if ps, err := strconv.ParseFloat(m[1], 64); err == nil && ps > 0 {
			pageSize = ps
		}
	}

	var anonymous, purgeable, active, wired, compressed float64
	for _, line := range strings.Split(vm, "\n") {
		parts := strings.SplitN(line, ":", 2)
		if len(parts) != 2 {
			continue
		}
		v, _ := strconv.ParseFloat(strings.Trim(strings.TrimSpace(parts[1]), "."), 64)
		switch strings.TrimSpace(parts[0]) {
		case "Anonymous pages":
			anonymous = v
		case "Pages purgeable":
			purgeable = v
		case "Pages active":
			active = v
		case "Pages wired down":
			wired = v
		case "Pages occupied by compressor":
			compressed = v
		}
	}

	appPages := anonymous - purgeable
	if anonymous == 0 {
		appPages = active
	}
	if appPages < 0 {
		appPages = 0
	}
	usedBytes := (appPages + wired + compressed) * pageSize
	usedPct = (usedBytes / totalBytes) * 100.0
	return
}

// readDisk reports storage in SI decimal GB (1e9) matching macOS Finder & System Settings.
func readDisk(path string) (totalGB, usedGB, freeGB, usedPct float64) {
	var st syscall.Statfs_t
	if err := syscall.Statfs(path, &st); err != nil {
		if err := syscall.Statfs("/", &st); err != nil {
			return 0, 0, 0, 0
		}
	}
	bsize := float64(st.Bsize)
	const siGB = 1_000_000_000.0
	totalGB = float64(st.Blocks) * bsize / siGB
	freeGB = float64(st.Bavail) * bsize / siGB
	usedGB = totalGB - freeGB
	if usedGB < 0 {
		usedGB = 0
	}
	if totalGB > 0 {
		usedPct = (usedGB / totalGB) * 100.0
	}
	return
}
