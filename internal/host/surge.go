package host

import (
	"context"
	"encoding/json"
	"net/http"
	"os"
	"os/exec"
	"strings"
	"sync"
	"time"

	"pulsebar/internal/model"
)

const surgeCLIPath = "/Applications/Surge.app/Contents/Applications/surge-cli"

// CollectSurgeSnapshot performs a lightweight, read-only AI exit timezone probe (cached 5m, zero node-test sweeps).
// Works universally with any Surge profile (via `surge-cli http probe`) or without Surge at all (via `ipwho.is`).
func CollectSurgeSnapshot() *model.NetSnapshot {
	nowStr := time.Now().Format(time.RFC3339)
	hasSurge := false
	if _, err := os.Stat(surgeCLIPath); err == nil {
		hasSurge = true
	}
	exitTZ := detectEgressGeoTZ(hasSurge)
	return &model.NetSnapshot{
		SurgeRunning: hasSurge && exitTZ != nil && exitTZ.Node != "",
		AIExitTZ:     exitTZ,
		CheckedAt:    nowStr,
	}
}

var (
	geoMu       sync.Mutex
	geoCached   *model.EgressTZInfo
	geoCachedAt time.Time
)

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
	"LAX": {"US", "Los Angeles", "America/Los_Angeles"},
	"SJC": {"US", "San Jose", "America/Los_Angeles"},
	"SFO": {"US", "San Francisco", "America/Los_Angeles"},
	"SEA": {"US", "Seattle", "America/Los_Angeles"},
	"PDX": {"US", "Portland", "America/Los_Angeles"},
	"LAS": {"US", "Las Vegas", "America/Los_Angeles"},
	"PHX": {"US", "Phoenix", "America/Phoenix"},
	"DFW": {"US", "Dallas", "America/Chicago"},
	"IAH": {"US", "Houston", "America/Chicago"},
	"ORD": {"US", "Chicago", "America/Chicago"},
	"DEN": {"US", "Denver", "America/Denver"},
	"EWR": {"US", "Newark", "America/New_York"},
	"JFK": {"US", "New York", "America/New_York"},
	"IAD": {"US", "Ashburn", "America/New_York"},
	"ATL": {"US", "Atlanta", "America/New_York"},
	"MIA": {"US", "Miami", "America/New_York"},
	"BOS": {"US", "Boston", "America/New_York"},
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
	"LHR": {"GB", "London", "Europe/London"},
	"FRA": {"DE", "Frankfurt", "Europe/Berlin"},
	"AMS": {"NL", "Amsterdam", "Europe/Amsterdam"},
	"CDG": {"FR", "Paris", "Europe/Paris"},
	"YYZ": {"CA", "Toronto", "America/Toronto"},
	"YVR": {"CA", "Vancouver", "America/Vancouver"},
}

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

func detectEgressGeoTZ(hasSurge bool) *model.EgressTZInfo {
	geoMu.Lock()
	if geoCached != nil && time.Since(geoCachedAt) < 5*time.Minute {
		cp := *geoCached
		geoMu.Unlock()
		return &cp
	}
	geoMu.Unlock()

	var info *model.EgressTZInfo
	if hasSurge {
		if pol, iata := probeSurgeAIExitPoP(); iata != "" {
			if pop, ok := iataPopTable[iata]; ok {
				loc := countryLocaleTable[pop.country]
				if loc == "" {
					loc = "en_US.UTF-8"
				}
				info = &model.EgressTZInfo{
					Node:    pol,
					Country: pop.country,
					City:    pop.city,
					TZ:      pop.tz,
					Locale:  loc,
				}
			}
		}
	}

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
	geoMu.Unlock()

	cp := *info
	return &cp
}
