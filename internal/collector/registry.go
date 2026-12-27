package collector

import (
	"mac-muse-exporter/internal/cursor"
	"mac-muse-exporter/internal/model"
)

// ScanTarget describes a directory root and filename suffix a provider watches.
type ScanTarget struct {
	Root   string
	Suffix string
}

// LineProvider parses incremental JSONL log lines for a single AI tool.
type LineProvider interface {
	Name() string
	DedupeLabel() string
	Targets(home string) []ScanTarget
	ParseLine(line []byte, fc *cursor.FileCursor, st *cursor.State)
}

// DBProvider performs custom incremental scans (e.g. SQLite databases).
type DBProvider interface {
	Name() string
	DedupeLabel() string
	Scan(home string, st *cursor.State) bool
}

var (
	lineProviders []LineProvider
	dbProviders   []DBProvider
)

// RegisterLineProvider registers a JSONL-based AI tool parser.
func RegisterLineProvider(p LineProvider) {
	lineProviders = append(lineProviders, p)
}

// RegisterDBProvider registers a DB-based AI tool parser.
func RegisterDBProvider(p DBProvider) {
	dbProviders = append(dbProviders, p)
}

// AllLineProviders returns all registered line providers.
func AllLineProviders() []LineProvider { return lineProviders }

// AllDBProviders returns all registered DB providers.
func AllDBProviders() []DBProvider { return dbProviders }

// DedupeSummary builds the human-readable dedupe mode summary from registered providers.
func DedupeSummary() string {
	out := "per-tool-exact ("
	first := true
	for _, p := range lineProviders {
		if !first {
			out += ", "
		}
		out += p.DedupeLabel()
		first = false
	}
	for _, p := range dbProviders {
		if !first {
			out += ", "
		}
		out += p.DedupeLabel()
		first = false
	}
	return out + ")"
}

// ISODay converts an RFC3339 timestamp string to local YYYY-MM-DD.
func ISODay(ts string) string {
	return isoDay(ts)
}

// Unused import guard for model when providers import collector.
var _ model.TokenBucket
