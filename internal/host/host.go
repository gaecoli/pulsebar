package host

import (
	"context"
	"os"
	"os/exec"
	"runtime"
	"strconv"
	"strings"
	"time"

	"pulsebar/internal/model"
)

// ExporterPerf exposes Go exporter's own memory and GC metrics for self-monitoring.
type ExporterPerf struct {
	PID         int     `json:"pid"`
	RSSMB       float64 `json:"rss_mb"`
	HeapAllocMB float64 `json:"heap_alloc_mb"`
	HeapSysMB   float64 `json:"heap_sys_mb"`
	NumGC       uint32  `json:"num_gc"`
	Goroutines  int     `json:"goroutines"`
	GoVersion   string  `json:"go_version"`
	UptimeSec   int64   `json:"uptime_sec"`
}

var startTime = time.Now()

func CollectExporterPerf() ExporterPerf {
	var ms runtime.MemStats
	runtime.ReadMemStats(&ms)
	return ExporterPerf{
		PID:         os.Getpid(),
		RSSMB:       round2(readSelfRSSMB()),
		HeapAllocMB: round2(float64(ms.HeapAlloc) / (1024 * 1024)),
		HeapSysMB:   round2(float64(ms.HeapSys) / (1024 * 1024)),
		NumGC:       ms.NumGC,
		Goroutines:  runtime.NumGoroutine(),
		GoVersion:   runtime.Version(),
		UptimeSec:   int64(time.Since(startTime).Seconds()),
	}
}

func readSelfRSSMB() float64 {
	out := runQuick("/bin/ps", "-o", "rss=", "-p", strconv.Itoa(os.Getpid()))
	kb, err := strconv.ParseFloat(strings.TrimSpace(out), 64)
	if err != nil {
		return 0
	}
	return kb / 1024.0
}

// CollectHostStatus aggregates host telemetry with power-save gating when locked & away.
func CollectHostStatus(deviceLabel string, recentAgentActive bool) model.HostStatus {
	hn, _ := os.Hostname()
	idle := readIdleSeconds()
	locked := readScreenLocked()

	presence := "active"
	switch {
	case !locked && idle < 300:
		presence = "active"
	case recentAgentActive:
		presence = "working"
	case !locked && idle < 1800:
		presence = "idle"
	default:
		presence = "away"
	}

	memTotalGB, memUsedPct := readMemory()
	diskTotalGB, diskUsedGB, diskFreeGB, diskUsedPct := readDisk("/System/Volumes/Data")

	var netRxKBps, netTxKBps float64
	var topProcs, topMemProcs []model.ProcInfo
	var activeAgents []string
	var selfRSSMB, cpuUsedPct float64
	if presence != "away" {
		netRxKBps, netTxKBps = readNetSpeedKBps()
		topProcs, topMemProcs, activeAgents, selfRSSMB, cpuUsedPct = scanProcesses(3)
	}
	batPct, charging, healthPct, cycles := readBattery()

	return model.HostStatus{
		Hostname:         hn,
		DeviceLabel:      deviceLabel,
		Online:           true,
		Presence:         presence,
		ScreenLocked:     locked,
		IdleSeconds:      idle,
		UptimeSeconds:    readUptimeSeconds(),
		CPUCores:         runtime.NumCPU(),
		CPUUsedPct:       round2(cpuUsedPct),
		Load1:            round2(readLoad1()),
		MemUsedPct:       round2(memUsedPct),
		MemTotalGB:       round2(memTotalGB),
		DiskUsedGB:       round2(diskUsedGB),
		DiskFreeGB:       round2(diskFreeGB),
		DiskTotalGB:      round2(diskTotalGB),
		DiskUsedPct:      round2(diskUsedPct),
		NetRxKBps:        round2(netRxKBps),
		NetTxKBps:        round2(netTxKBps),
		TopProcs:         topProcs,
		TopMemProcs:      topMemProcs,
		BatteryPct:       batPct,
		Charging:         charging,
		BatteryHealthPct: healthPct,
		BatteryCycles:    cycles,
		ActiveAgents:     activeAgents,
		ExporterRSSMB:    round2(selfRSSMB),
		CheckedAt:        time.Now().Format(time.RFC3339),
	}
}

func runQuick(name string, args ...string) string {
	ctx, cancel := context.WithTimeout(context.Background(), 1500*time.Millisecond)
	defer cancel()
	out, err := exec.CommandContext(ctx, name, args...).Output()
	if err != nil {
		return ""
	}
	return string(out)
}

func round2(v float64) float64 {
	return float64(int64(v*100+0.5)) / 100
}
