package host

import (
	"context"
	"encoding/json"
	"net/http"
	"os"
	"os/exec"
	"sort"
	"strings"
	"sync"
	"time"

	"pulsebar/internal/model"
)

const surgeCLIPath = "/Applications/Surge.app/Contents/Applications/surge-cli"

// policyGroup represents a single dynamically discovered Surge policy group from `surge-cli policy-group list`.
type policyGroup struct {
	Name     string
	Kind     string // "select", "url-test", "fallback", "other"
	Selected string
	Options  []policyOption
}

type policyOption struct {
	Name   string
	Type   string // e.g. "Shadowsocks", "VLESS", "Manual Selection Group", "DIRECT"
	IsLeaf bool
}

// CollectSurgeSnapshot dynamically discovers ALL Surge policy groups, active auto-test winners,
// real AI exit routing (via `surge-cli rule match`), and per-node latencies — with ZERO hardcoded group/node names.
// When Surge is not installed or not running, it still returns active system GeoIP/TZ gracefully.
func CollectSurgeSnapshot() *model.NetSnapshot {
	nowStr := time.Now().Format(time.RFC3339)
	if _, err := os.Stat(surgeCLIPath); err != nil {
		return &model.NetSnapshot{
			SurgeRunning: false,
			AIExitTZ:     detectEgressGeoTZ(""),
			CheckedAt:    nowStr,
		}
	}

	// 1. Fetch active auto-test / fallback winners in one call
	autoWinners := dumpAutoTestWinners()
	// 2. Fetch the complete policy group graph in ONE call (zero hardcoded group names!)
	graph := fetchPolicyGraph()
	if len(graph) == 0 && len(autoWinners) == 0 {
		return &model.NetSnapshot{
			SurgeRunning: false,
			AIExitTZ:     detectEgressGeoTZ(""),
			CheckedAt:    nowStr,
		}
	}

	// Build selected map (all Manual Selection Groups) & reverse map (leafNode -> containing Manual Selection Group)
	selected := make(map[string]string)
	leafToSelectGroup := make(map[string]string)
	for _, g := range graph {
		if g.Kind == "select" && g.Selected != "" {
			selected[g.Name] = g.Selected
			for _, opt := range g.Options {
				if opt.IsLeaf && leafToSelectGroup[opt.Name] == "" {
					leafToSelectGroup[opt.Name] = g.Name
				}
			}
		}
	}

	// 3. Resolve exact active AI exit policy dynamically using Surge's own rule matcher!
	aiLeafNode := matchRulePolicy("api.anthropic.com")
	if aiLeafNode == "" {
		aiLeafNode = matchRulePolicy("chatgpt.com")
	}

	// 4. Discover leaf proxy nodes to probe (prioritizing active winners & AI exit, max 12)
	type probeTarget struct {
		name        string
		group       string
		switchGroup string
	}
	var targets []probeTarget
	seen := make(map[string]struct{})
	addTarget := func(nodeName, groupName string) {
		if len(targets) >= 12 || nodeName == "" {
			return
		}
		if _, ok := seen[nodeName]; ok {
			return
		}
		seen[nodeName] = struct{}{}
		sw := leafToSelectGroup[nodeName]
		if sw == "" {
			// If groupName itself is a select group, use it; otherwise find any select group referencing groupName
			if g, ok := graph[groupName]; ok && g.Kind == "select" {
				sw = g.Name
			} else {
				for _, cand := range graph {
					if cand.Kind != "select" {
						continue
					}
					for _, opt := range cand.Options {
						if opt.Name == groupName {
							sw = cand.Name
							break
						}
					}
					if sw != "" {
						break
					}
				}
			}
		}
		targets = append(targets, probeTarget{name: nodeName, group: groupName, switchGroup: sw})
	}

	// Priority A: currently active AI exit leaf node
	if aiLeafNode != "" && !isBuiltinPolicy(aiLeafNode) {
		addTarget(aiLeafNode, findGroupForLeaf(graph, aiLeafNode))
	}
	// Priority B: winners of all auto-test / fallback groups
	autoKeys := make([]string, 0, len(autoWinners))
	for k := range autoWinners {
		autoKeys = append(autoKeys, k)
	}
	sort.Strings(autoKeys)
	for _, grp := range autoKeys {
		winner := autoWinners[grp]
		if !isBuiltinPolicy(winner) {
			if _, isGrp := graph[winner]; !isGrp {
				addTarget(winner, grp)
			}
		}
	}
	// Priority C: sibling leaf nodes inside auto-test groups, then manual select groups
	for _, grp := range autoKeys {
		if g, ok := graph[grp]; ok {
			for _, opt := range g.Options {
				if opt.IsLeaf {
					addTarget(opt.Name, grp)
				}
			}
		}
	}
	selectKeys := make([]string, 0, len(graph))
	for k, g := range graph {
		if g.Kind == "select" {
			selectKeys = append(selectKeys, k)
		}
	}
	sort.Strings(selectKeys)
	for _, grp := range selectKeys {
		for _, opt := range graph[grp].Options {
			if opt.IsLeaf {
				addTarget(opt.Name, grp)
			}
		}
	}

	// 5. Probe discovered nodes with bounded 3-worker pool
	nodes := make([]model.NodeLatency, len(targets))
	var wg sync.WaitGroup
	sem := make(chan struct{}, 3)
	for i, t := range targets {
		wg.Add(1)
		go func(idx int, tgt probeTarget) {
			defer wg.Done()
			sem <- struct{}{}
			defer func() { <-sem }()
			nl := probeSurgeNode(tgt.name, tgt.group)
			nl.SwitchGroup = tgt.switchGroup
			nodes[idx] = nl
		}(i, t)
	}
	wg.Wait()

	return &model.NetSnapshot{
		SurgeRunning: true,
		Groups:       autoWinners,
		Selected:     selected,
		Nodes:        nodes,
		AIExitTZ:     detectEgressGeoTZ(aiLeafNode),
		CheckedAt:    nowStr,
	}
}

func isBuiltinPolicy(name string) bool {
	u := strings.ToUpper(strings.TrimSpace(name))
	return u == "" || u == "DIRECT" || u == "REJECT" || u == "REJECT-TINYGIF" || u == "REJECT-DROP" ||
		strings.HasPrefix(name, "Traffic:") || strings.HasPrefix(name, "Expire:")
}

func findGroupForLeaf(graph map[string]policyGroup, leaf string) string {
	// Prefer non-select (auto-test) group first, then select group
	for _, g := range graph {
		if g.Kind != "select" {
			for _, opt := range g.Options {
				if opt.Name == leaf {
					return g.Name
				}
			}
		}
	}
	for _, g := range graph {
		for _, opt := range g.Options {
			if opt.Name == leaf {
				return g.Name
			}
		}
	}
	return "Active"
}

func dumpAutoTestWinners() map[string]string {
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	out, err := exec.CommandContext(ctx, surgeCLIPath, "dump", "auto-test-group-result").Output()
	if err != nil {
		return nil
	}
	groups := make(map[string]string)
	for _, line := range strings.Split(string(out), "\n") {
		parts := strings.SplitN(line, ":", 2)
		if len(parts) == 2 {
			k := strings.TrimSpace(parts[0])
			v := strings.TrimSpace(parts[1])
			if k != "" && v != "" {
				groups[k] = v
			}
		}
	}
	return groups
}

// fetchPolicyGraph parses `surge-cli policy-group list` into a full structured policy graph in ONE call.
func fetchPolicyGraph() map[string]policyGroup {
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	out, err := exec.CommandContext(ctx, surgeCLIPath, "policy-group", "list").Output()
	if err != nil {
		return nil
	}

	graph := make(map[string]policyGroup)
	var cur *policyGroup
	flush := func() {
		if cur != nil && cur.Name != "" {
			graph[cur.Name] = *cur
		}
	}

	for _, rawLine := range strings.Split(string(out), "\n") {
		if strings.TrimSpace(rawLine) == "" {
			continue
		}
		// Top-level group header (no leading space): "AI (Manual Selection Group)"
		if !strings.HasPrefix(rawLine, " ") && !strings.HasPrefix(rawLine, "\t") {
			flush()
			name, kindStr := splitNameAndParen(strings.TrimSpace(rawLine))
			kind := "other"
			low := strings.ToLower(kindStr)
			switch {
			case strings.Contains(low, "manual") || strings.Contains(low, "select"):
				kind = "select"
			case strings.Contains(low, "url-test") || strings.Contains(low, "smart"):
				kind = "url-test"
			case strings.Contains(low, "fallback"):
				kind = "fallback"
			}
			cur = &policyGroup{Name: name, Kind: kind}
			continue
		}
		if cur == nil {
			continue
		}
		trimmed := strings.TrimSpace(rawLine)
		if strings.HasPrefix(trimmed, "Selected:") {
			cur.Selected = strings.TrimSpace(strings.TrimPrefix(trimmed, "Selected:"))
			continue
		}
		if trimmed == "Options:" {
			continue
		}
		// Option line: "GZ-mk-US (Shadowsocks) [POLICY::...]"
		if idx := strings.Index(trimmed, " [POLICY::"); idx > 0 {
			trimmed = strings.TrimSpace(trimmed[:idx])
		}
		optName, optType := splitNameAndParen(trimmed)
		if isBuiltinPolicy(optName) {
			continue
		}
		lowType := strings.ToLower(optType)
		isLeaf := !strings.Contains(lowType, "group") && lowType != "direct" && lowType != "reject" && optType != ""
		cur.Options = append(cur.Options, policyOption{Name: optName, Type: optType, IsLeaf: isLeaf})
	}
	flush()
	return graph
}

func splitNameAndParen(s string) (name, paren string) {
	open := strings.LastIndex(s, "(")
	close := strings.LastIndex(s, ")")
	if open > 0 && close > open {
		return strings.TrimSpace(s[:open]), strings.TrimSpace(s[open+1 : close])
	}
	return strings.TrimSpace(s), ""
}

// matchRulePolicy asks Surge itself which final policy handles a domain — 100% profile-agnostic.
func matchRulePolicy(domain string) string {
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	out, err := exec.CommandContext(ctx, surgeCLIPath, "rule", "match", domain).Output()
	if err != nil {
		return ""
	}
	for _, line := range strings.Split(string(out), "\n") {
		trimmed := strings.TrimSpace(line)
		if strings.HasPrefix(trimmed, "Policy:") {
			return strings.TrimSpace(strings.TrimPrefix(trimmed, "Policy:"))
		}
	}
	return ""
}

func probeSurgeNode(name, group string) model.NodeLatency {
	res := model.NodeLatency{Name: name, Group: group, Level: "red"}
	ctx, cancel := context.WithTimeout(context.Background(), 6*time.Second)
	defer cancel()
	out, err := exec.CommandContext(ctx, surgeCLIPath, "test-policy", name).Output()
	if err != nil {
		res.Error = "timeout"
		return res
	}
	text := strings.TrimSpace(string(out))
	if text == "" {
		res.Error = "empty"
		return res
	}

	// Support JSON output if Surge returns JSON, otherwise parse standard text: "GZ-mk-US: RTT 198 ms, Total 604 ms"
	if strings.HasPrefix(text, "{") {
		var raw map[string]struct {
			TCP           int    `json:"tcp"`
			Receive       int    `json:"receive"`
			Available     int    `json:"available"`
			RoundOneTotal int    `json:"round-one-total"`
			Error         string `json:"error"`
		}
		if err := json.Unmarshal(out, &raw); err == nil {
			for _, d := range raw {
				res.TCPMs = d.TCP
				res.RTTMs = d.Receive
				if res.RTTMs == 0 && d.Available > 0 {
					res.RTTMs = d.Available
				}
				res.TotalMs = d.RoundOneTotal
				if d.Error != "" {
					res.Error = d.Error
					return res
				}
				res.OK = true
				break
			}
		}
	} else {
		low := strings.ToLower(text)
		if strings.Contains(low, "failed") || strings.Contains(low, "error") || strings.Contains(low, "timeout") {
			res.Error = "unreachable"
			return res
		}
		extractMs := func(label string) int {
			idx := strings.Index(low, label)
			if idx < 0 {
				return 0
			}
			rest := strings.TrimSpace(low[idx+len(label):])
			fields := strings.Fields(rest)
			if len(fields) == 0 {
				return 0
			}
			n := 0
			for _, ch := range fields[0] {
				if ch >= '0' && ch <= '9' {
					n = n*10 + int(ch-'0')
				} else {
					break
				}
			}
			return n
		}
		res.RTTMs = extractMs("rtt ")
		res.TotalMs = extractMs("total ")
		res.TCPMs = extractMs("tcp ")
		if res.RTTMs == 0 && res.TotalMs > 0 {
			res.RTTMs = res.TotalMs
		}
		if res.RTTMs > 0 {
			res.OK = true
		} else {
			res.Error = "parse_error"
			return res
		}
	}

	if !res.OK {
		res.Level = "red"
		return res
	}
	switch {
	case res.RTTMs > 0 && res.RTTMs <= 180:
		res.Level = "green"
	case res.RTTMs > 0 && res.RTTMs <= 340:
		res.Level = "orange"
	default:
		res.Level = "red"
	}
	return res
}

// MARK: - Universal Exit GeoIP & IANA Timezone Detection (5m Cache, Works With or Without Surge)

var (
	geoMu       sync.Mutex
	geoCached   *model.EgressTZInfo
	geoCachedAt time.Time
	geoNodeKey  string
)

// Declarative ISO-country -> default locale table (generic, zero user-specific strings).
var countryLocaleTable = map[string]string{
	"US": "en_US.UTF-8",
	"GB": "en_GB.UTF-8",
	"CA": "en_CA.UTF-8",
	"AU": "en_AU.UTF-8",
	"SG": "en_SG.UTF-8",
	"JP": "ja_JP.UTF-8",
	"KR": "ko_KR.UTF-8",
	"TW": "zh_TW.UTF-8",
	"HK": "zh_HK.UTF-8",
	"DE": "de_DE.UTF-8",
	"FR": "fr_FR.UTF-8",
}

// Standard Cloudflare IATA PoP -> real exit location & IANA timezone (100% node-name agnostic).
var iataPopTable = map[string]struct {
	country string
	city    string
	tz      string
}{
	// US West
	"LAX": {"US", "Los Angeles", "America/Los_Angeles"},
	"SJC": {"US", "San Jose", "America/Los_Angeles"},
	"SFO": {"US", "San Francisco", "America/Los_Angeles"},
	"SEA": {"US", "Seattle", "America/Los_Angeles"},
	"PDX": {"US", "Portland", "America/Los_Angeles"},
	"LAS": {"US", "Las Vegas", "America/Los_Angeles"},
	"PHX": {"US", "Phoenix", "America/Phoenix"},
	// US Central / Mountain
	"DFW": {"US", "Dallas", "America/Chicago"},
	"IAH": {"US", "Houston", "America/Chicago"},
	"ORD": {"US", "Chicago", "America/Chicago"},
	"DEN": {"US", "Denver", "America/Denver"},
	// US East
	"EWR": {"US", "Newark", "America/New_York"},
	"JFK": {"US", "New York", "America/New_York"},
	"IAD": {"US", "Ashburn", "America/New_York"},
	"ATL": {"US", "Atlanta", "America/New_York"},
	"MIA": {"US", "Miami", "America/New_York"},
	"BOS": {"US", "Boston", "America/New_York"},
	// Asia-Pacific
	"NRT": {"JP", "Tokyo", "Asia/Tokyo"},
	"HND": {"JP", "Tokyo", "Asia/Tokyo"},
	"KIX": {"JP", "Osaka", "Asia/Tokyo"},
	"SIN": {"SG", "Singapore", "Asia/Singapore"},
	"TPE": {"TW", "Taipei", "Asia/Taipei"},
	"KHH": {"TW", "Kaohsiung", "Asia/Taipei"},
	"HKG": {"HK", "Hong Kong", "Asia/Hong_Kong"},
	"ICN": {"KR", "Seoul", "Asia/Seoul"},
	"SYD": {"AU", "Sydney", "Australia/Sydney"},
	"MEL": {"AU", "Melbourne", "Australia/Melbourne"},
	// Europe / Canada
	"LHR": {"GB", "London", "Europe/London"},
	"FRA": {"DE", "Frankfurt", "Europe/Berlin"},
	"AMS": {"NL", "Amsterdam", "Europe/Amsterdam"},
	"CDG": {"FR", "Paris", "Europe/Paris"},
	"YYZ": {"CA", "Toronto", "America/Toronto"},
	"YVR": {"CA", "Vancouver", "America/Vancouver"},
}

// probeSurgeAIExitPoP probes https://api.anthropic.com through Surge's real AI routing rule
// and extracts the actual Cloudflare PoP IATA code from `cf-ray` (works regardless of node/group naming).
func probeSurgeAIExitPoP() (policy string, iata string) {
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	out, err := exec.CommandContext(ctx, surgeCLIPath, "http", "probe", "https://api.anthropic.com").Output()
	if err != nil {
		return "", ""
	}
	for _, line := range strings.Split(string(out), "\n") {
		t := strings.TrimSpace(line)
		low := strings.ToLower(t)
		if strings.HasPrefix(low, "policy:") {
			policy = strings.TrimSpace(t[len("policy:"):])
		} else if strings.HasPrefix(low, "cf-ray:") {
			val := strings.TrimSpace(t[len("cf-ray:"):])
			if idx := strings.LastIndex(val, "-"); idx >= 0 && idx+1 < len(val) {
				iata = strings.ToUpper(strings.TrimSpace(val[idx+1:]))
			}
		}
	}
	return policy, iata
}

func detectEgressGeoTZ(activeNode string) *model.EgressTZInfo {
	geoMu.Lock()
	if geoCached != nil && geoNodeKey == activeNode && time.Since(geoCachedAt) < 5*time.Minute {
		cp := *geoCached
		geoMu.Unlock()
		return &cp
	}
	geoMu.Unlock()

	var info *model.EgressTZInfo

	// Primary (when Surge is active): probe api.anthropic.com directly via Surge's real rule engine -> zero split-routing mismatch!
	if activeNode != "" {
		if pol, iata := probeSurgeAIExitPoP(); iata != "" {
			if pop, ok := iataPopTable[iata]; ok {
				loc := countryLocaleTable[pop.country]
				if loc == "" {
					loc = "en_US.UTF-8"
				}
				nodeName := pol
				if nodeName == "" {
					nodeName = activeNode
				}
				info = &model.EgressTZInfo{
					Node:    nodeName,
					Country: pop.country,
					City:    pop.city,
					TZ:      pop.tz,
					Locale:  loc,
				}
			}
		}
	}

	// Universal fallback (non-Surge users or unrecognized PoP): query ipwho.is over active system network
	if info == nil {
		ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
		defer cancel()
		if req, err := http.NewRequestWithContext(ctx, http.MethodGet, "https://ipwho.is/", nil); err == nil {
			req.Header.Set("User-Agent", "PulseBar/1.3")
			if resp, err := http.DefaultClient.Do(req); err == nil {
				defer resp.Body.Close()
				var geo struct {
					Success     bool   `json:"success"`
					CountryCode string `json:"country_code"`
					City        string `json:"city"`
					Timezone    struct {
						ID string `json:"id"`
					} `json:"timezone"`
				}
				if err := json.NewDecoder(resp.Body).Decode(&geo); err == nil && geo.Success && geo.Timezone.ID != "" {
					cc := strings.ToUpper(geo.CountryCode)
					loc := countryLocaleTable[cc]
					if loc == "" {
						loc = "en_US.UTF-8"
					}
					info = &model.EgressTZInfo{
						Node:    activeNode,
						Country: cc,
						City:    geo.City,
						TZ:      geo.Timezone.ID,
						Locale:  loc,
					}
				}
			}
		}
	}

	if info == nil {
		return nil
	}

	geoMu.Lock()
	geoCached = info
	geoCachedAt = time.Now()
	geoNodeKey = activeNode
	geoMu.Unlock()

	cp := *info
	return &cp
}
