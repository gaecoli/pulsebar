package host

import (
	"os"
	"runtime"
	"sort"
	"strconv"
	"strings"

	"pulsebar/internal/model"
)

// Declarative table of known AI coding agents (zero scattered string checks).
var knownAgents = []struct {
	displayName string
	matchKey    string
}{
	{"Orca", "orca"},
	{"Muse", "muse"},
	{"Antigravity", "antigravity"},
	{"Claude Code", "claude"},
	{"Codex", "codex"},
	{"GitHub Copilot", "copilot"},
	{"DeepSeek", "deepseek"},
	{"OpenCode", "opencode"},
}

// scanProcesses performs a single `ps` scan to produce both Top-CPU and Top-Memory process lists + active AI agents.
func scanProcesses(limit int) (topProcs []model.ProcInfo, topMemProcs []model.ProcInfo, activeAgents []string, selfRSSMB float64, cpuUsedPct float64) {
	out := runQuick("/bin/ps", "-Aceo", "pid=,pcpu=,rss=,comm=")
	selfPID := os.Getpid()
	agentFound := make([]bool, len(knownAgents))
	var procs []model.ProcInfo
	var cpuSum float64

	for _, line := range strings.Split(out, "\n") {
		line = strings.TrimSpace(line)
		if line == "" {
			continue
		}
		f := strings.Fields(line)
		if len(f) < 4 {
			continue
		}
		pid, err0 := strconv.Atoi(f[0])
		cpu, err1 := strconv.ParseFloat(f[1], 64)
		rssKB, err2 := strconv.ParseFloat(f[2], 64)
		if err0 != nil || err1 != nil || err2 != nil {
			continue
		}
		cpuSum += cpu
		if pid == selfPID {
			selfRSSMB = rssKB / 1024.0
			continue
		}
		name := strings.Join(f[3:], " ")
		if idx := strings.LastIndex(name, "/"); idx >= 0 {
			name = name[idx+1:]
		}
		if name == "ps" {
			continue
		}
		low := strings.ToLower(name)
		for i, ag := range knownAgents {
			if !agentFound[i] && strings.Contains(low, ag.matchKey) {
				agentFound[i] = true
			}
		}
		procs = append(procs, model.ProcInfo{
			PID:    pid,
			Name:   name,
			CPUPct: round2(cpu),
			MemMB:  round2(rssKB / 1024.0),
		})
	}

	cores := float64(runtime.NumCPU())
	if cores <= 0 {
		cores = 1
	}
	cpuUsedPct = cpuSum / cores
	if cpuUsedPct > 100 {
		cpuUsedPct = 100
	}

	for i, ag := range knownAgents {
		if agentFound[i] {
			activeAgents = append(activeAgents, ag.displayName)
		}
	}

	memProcs := make([]model.ProcInfo, len(procs))
	copy(memProcs, procs)

	sort.Slice(procs, func(i, j int) bool {
		if procs[i].CPUPct != procs[j].CPUPct {
			return procs[i].CPUPct > procs[j].CPUPct
		}
		return procs[i].MemMB > procs[j].MemMB
	})
	if len(procs) > limit {
		procs = procs[:limit]
	}

	sort.Slice(memProcs, func(i, j int) bool {
		if memProcs[i].MemMB != memProcs[j].MemMB {
			return memProcs[i].MemMB > memProcs[j].MemMB
		}
		return memProcs[i].CPUPct > memProcs[j].CPUPct
	})
	memLimit := limit * 3
	if len(memProcs) > memLimit {
		memProcs = memProcs[:memLimit]
	}

	return procs, memProcs, activeAgents, selfRSSMB, cpuUsedPct
}
