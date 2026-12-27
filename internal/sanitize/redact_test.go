package sanitize

import (
	"strings"
	"testing"
)

func TestRedactString(t *testing.T) {
	raw := `user=alice99@gmail.com key=sk-proj-1234567890abcdef token=ghp_1234567890abcdefghij path=/Users/peter/secret uuid=550e8400-e29b-41d4-a716-446655440000`
	got := RedactString(raw)

	forbidden := []string{
		"sk-proj-1234567890abcdef",
		"ghp_1234567890abcdefghij",
		"/Users/peter",
		"550e8400-e29b-41d4-a716-446655440000",
	}
	for _, f := range forbidden {
		if strings.Contains(got, f) {
			t.Fatalf("leaked sensitive pattern %q in %q", f, got)
		}
	}
	if !strings.Contains(got, "alice99@gmail.com") {
		t.Fatalf("expected readable email preserved, got %q", got)
	}
}

func TestPrivacyFuzzMatrix(t *testing.T) {
	cases := []struct {
		name      string
		input     string
		forbidden string
	}{
		{"openai_key", `{"k":"sk-proj-abc1234567890xyz"}`, "sk-proj-abc1234567890xyz"},
		{"github_pat", `{"k":"ghp_1234567890abcdefghij1234"}`, "ghp_1234567890abcdefghij1234"},
		{"jwt", `{"j":"eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c"}`, "SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c"},
		{"ssh_key", "-----BEGIN OPENSSH PRIVATE KEY-----\nabc123\n-----END OPENSSH PRIVATE KEY-----", "abc123"},
		{"db_uri", `{"db":"postgres://admin:supersecret@10.0.0.1:5432/prod"}`, "supersecret"},
		{"cookie", `{"hdr":"Cookie: session_id=topsecretvalue123"}`, "topsecretvalue123"},
		{"home_path", `{"p":"/Users/alice/private/key.pem"}`, "/Users/alice"},
		{"uuid", `{"u":"550e8400-e29b-41d4-a716-446655440000"}`, "550e8400-e29b-41d4-a716-446655440000"},
	}
	for _, tc := range cases {
		out := string(RedactJSONBytes([]byte(tc.input)))
		if strings.Contains(out, tc.forbidden) {
			t.Errorf("case %s leaked %q in %q", tc.name, tc.forbidden, out)
		}
	}
}

func TestShortenNodeError(t *testing.T) {
	if g := ShortenNodeError("The proxy server closed the connection during the protocol handshake..."); g != "handshake_rejected" {
		t.Fatalf("got %q", g)
	}
	if g := ShortenNodeError("Connection refused to 1.2.3.4:8080"); g != "connection_refused" {
		t.Fatalf("got %q", g)
	}
}
