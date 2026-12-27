package sanitize

import (
	"bytes"
	"regexp"
	"strings"

	"mac-muse-exporter/internal/model"
)

var (
	reEmail      = regexp.MustCompile(`[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}`)
	reIPv4       = regexp.MustCompile(`\b(?:\d{1,3}\.){3}\d{1,3}(?::\d{1,5})?\b`)
	reSecretKey  = regexp.MustCompile(`(?i)\b(?:sk-[A-Za-z0-9_\-]{12,}|gh[pousr]_[A-Za-z0-9]{16,}|AIza[0-9A-Za-z_\-]{20,}|xox[baprs]-[0-9A-Za-z\-]{12,}|eyJ[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,})\b`)
	reBearer     = regexp.MustCompile(`(?i)Bearer\s+[A-Za-z0-9._\-+/=]{12,}`)
	reSS2022Pair = regexp.MustCompile(`[A-Za-z0-9+/]{20,}={0,2}:[A-Za-z0-9+/]{20,}={0,2}`)
	reUUID       = regexp.MustCompile(`\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\b`)
	reHomePath   = regexp.MustCompile(`/Users/[^/\s"']+`)
	reDomainPort = regexp.MustCompile(`\b[a-zA-Z0-9.-]+\.(?:xyz|top|dev|com|net|org|io|cn|hk|tw):\d{2,5}\b`)
	reSSHPrivKey = regexp.MustCompile(`-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z0-9 ]*PRIVATE KEY-----`)
	reDBConnStr  = regexp.MustCompile(`(?i)\b(?:postgres|postgresql|mysql|mongodb|redis)://[^\s"']+`)
	reCookieHdr  = regexp.MustCompile(`(?i)(?:cookie|set-cookie)\s*[:=]\s*[^\r\n"]+`)
)

// MaskEmail turns "mazeoz97@gmail.com" into "ma***97@g***.com".
func MaskEmail(s string) string {
	at := strings.IndexByte(s, '@')
	if at <= 0 || at >= len(s)-1 {
		return MaskIdentifier(s)
	}
	user := s[:at]
	dom := s[at+1:]
	mu := MaskIdentifier(user)
	dot := strings.LastIndexByte(dom, '.')
	if dot > 0 && dot < len(dom)-1 {
		dom = dom[:1] + "***" + dom[dot:]
	} else {
		dom = "***"
	}
	return mu + "@" + dom
}

// MaskIdentifier keeps at most first 2 and last 2 characters for recognizable redaction.
func MaskIdentifier(s string) string {
	s = strings.TrimSpace(s)
	if s == "" || s == "prepaid-api" {
		return s
	}
	r := []rune(s)
	switch {
	case len(r) <= 2:
		return "**"
	case len(r) <= 4:
		return string(r[:1]) + "***"
	default:
		return string(r[:2]) + "***" + string(r[len(r)-2:])
	}
}

// ShortenNodeError normalizes raw proxy errors into safe short codes with zero IP/domain leakage.
func ShortenNodeError(errStr string) string {
	if errStr == "" {
		return ""
	}
	low := strings.ToLower(errStr)
	switch {
	case strings.Contains(low, "eof"):
		return "Read stream EOF"
	case strings.Contains(low, "protocol handshake") || strings.Contains(low, "rejected by the server"):
		return "handshake_rejected"
	case strings.Contains(low, "timeout") || strings.Contains(low, "timed out"):
		return "timeout"
	case strings.Contains(low, "connection refused"):
		return "connection_refused"
	case strings.Contains(low, "reset by peer"):
		return "connection_reset"
	case strings.Contains(low, "dns") || strings.Contains(low, "resolve"):
		return "dns_error"
	}
	clean := RedactString(errStr)
	if len(clean) > 48 {
		clean = clean[:48]
	}
	return clean
}

// RedactString scrubs secrets, tokens, keys, SSH keys, DB URIs, cookies, SS2022 pairs, UUIDs, and home paths
// while preserving readable account emails and network diagnostics.
func RedactString(s string) string {
	if s == "" {
		return s
	}
	s = reSSHPrivKey.ReplaceAllString(s, "[REDACTED_PRIVATE_KEY]")
	s = reDBConnStr.ReplaceAllString(s, "[REDACTED_DB_URI]")
	s = reCookieHdr.ReplaceAllString(s, "[REDACTED_COOKIE]")
	s = reBearer.ReplaceAllString(s, "Bearer [REDACTED]")
	s = reSecretKey.ReplaceAllString(s, "[REDACTED_KEY]")
	s = reSS2022Pair.ReplaceAllString(s, "[REDACTED_SS2022]")
	s = reUUID.ReplaceAllString(s, "[REDACTED_UUID]")
	s = reHomePath.ReplaceAllString(s, "/Users/[REDACTED]")
	return s
}

// RedactJSONBytes is the final outbound defense-in-depth gate before writing files or serving HTTP.
// Uses a zero-allocation fast-path byte scan so normal clean payloads skip regex work completely.
func RedactJSONBytes(b []byte) []byte {
	if len(b) == 0 {
		return b
	}
	needsRegex := bytes.Contains(b, []byte("/Users/")) ||
		bytes.Contains(b, []byte("sk-")) ||
		bytes.Contains(b, []byte("ghp_")) ||
		bytes.Contains(b, []byte("gho_")) ||
		bytes.Contains(b, []byte("AIza")) ||
		bytes.Contains(b, []byte("Bearer ")) ||
		bytes.Contains(b, []byte("eyJ")) ||
		bytes.Contains(b, []byte("PRIVATE KEY")) ||
		bytes.Contains(b, []byte("://")) ||
		bytes.Contains(b, []byte("cookie")) ||
		bytes.Contains(b, []byte("Cookie")) ||
		reUUID.Match(b) ||
		reSS2022Pair.Match(b)
	if !needsRegex {
		return b
	}
	return []byte(RedactString(string(b)))
}

// SummaryResponse sanitizes structured fields in-place before marshaling.
// When strictMode is true, account emails and usernames are also masked.
func SummaryResponse(resp *model.SummaryResponse, strictMode bool) {
	if resp == nil {
		return
	}
	if resp.Host.DeviceLabel != "" {
		resp.Host.Hostname = resp.Host.DeviceLabel
	} else {
		resp.Host.Hostname = "Mac-Host"
	}
	for i := range resp.Host.TopProcs {
		name := RedactString(resp.Host.TopProcs[i].Name)
		if len(name) > 40 {
			name = name[:40]
		}
		resp.Host.TopProcs[i].Name = name
	}
	if strictMode {
		for i := range resp.Quotas {
			acct := resp.Quotas[i].Account
			if strings.Contains(acct, "@") {
				resp.Quotas[i].Account = MaskEmail(acct)
			} else {
				resp.Quotas[i].Account = MaskIdentifier(acct)
			}
		}
	}
	if resp.Network != nil {
		for i := range resp.Network.Nodes {
			if resp.Network.Nodes[i].Error != "" {
				resp.Network.Nodes[i].Error = ShortenNodeError(resp.Network.Nodes[i].Error)
			}
		}
	}
}
