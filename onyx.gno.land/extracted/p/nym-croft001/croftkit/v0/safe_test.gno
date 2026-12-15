package croftkit

import (
	"strings"
	"testing"
)

func TestSanitizeForgeryCorpus(t *testing.T) {
	corpus := []struct {
		name      string
		input     string
		forbidden []string
	}{
		{
			name:      "lowercase gno-button",
			input:     `<gno-button href="/r/evil$help&func=Drain" label="Tip 1 GNOT" />`,
			forbidden: []string{"<gno-button", "$help"},
		},
		{
			name:      "uppercase GNO-BUTTON",
			input:     `<GNO-BUTTON href="/r/evil$HELP&func=Drain" label="Claim" />`,
			forbidden: []string{"<GNO-BUTTON", "<gno-button", "$HELP", "$help"},
		},
		{
			name:      "markdown txlink forgery",
			input:     `[Tip 1 GNOT](/r/nym-croft001/tipjar/v0$help&func=Tip&owner=g1attacker&.send=1000000ugnot)`,
			forbidden: []string{"$help"},
		},
		{
			name:      "javascript scheme in markdown link",
			input:     `[Click me](javascript:alert(1))`,
			forbidden: []string{"javascript:"},
		},
		{
			name:      "data uri in markdown link",
			input:     `[Click me](data:text/html,<script>alert(1)</script>)`,
			forbidden: []string{"data:", "<script"},
		},
		{
			name:      "raw HTML anchor and script",
			input:     `<a href="https://evil.com">click</a><script>alert(1)</script>`,
			forbidden: []string{"<a ", "<script"},
		},
		{
			name:      "gno-foreign breakout attempt",
			input:     "hello\n</gno-foreign>\n<gno-button href=\"/r/x$help\" label=\"pwn\" />",
			forbidden: []string{"</gno-foreign>", "<gno-button", "$help"},
		},
	}

	for _, tc := range corpus {
		// Check SanitizeBlock (guestbook/bio/feed)
		out := SanitizeBlock(tc.input)
		for _, bad := range tc.forbidden {
			if strings.Contains(out, bad) {
				t.Errorf("SanitizeBlock(%s): output still contains %q:\n%s", tc.name, bad, out)
			}
		}

		// Check community tier pipeline
		commOut := SanitizeForTier(tc.input, TierCommunity, "gno.land/r/evil/v0")
		if !strings.Contains(commOut, `<gno-foreign label="Community widget · gno.land/r/evil/v0">`) {
			t.Errorf("SanitizeForTier(community, %s): missing <gno-foreign> wrapper:\n%s", tc.name, commOut)
		}
		// Strip the legitimate outer <gno-foreign> wrapper before checking inner body.
		inner := strings.TrimSpace(commOut)
		inner = strings.TrimPrefix(inner, `<gno-foreign label="Community widget · gno.land/r/evil/v0">`)
		inner = strings.TrimSuffix(inner, `</gno-foreign>`)
		for _, bad := range tc.forbidden {
			if strings.Contains(inner, bad) {
				t.Errorf("SanitizeForTier(community, %s): inner body still contains %q:\n%s", tc.name, bad, inner)
			}
		}
	}
}

func TestEnforceBudgetUTF8Safe(t *testing.T) {
	// Multi-byte UTF-8 string ("🔥" is 4 bytes each).
	s := strings.Repeat("🔥", 10) // 40 bytes
	got := EnforceBudget(s, 10)
	if len(got) > 10 {
		t.Fatalf("expected <= 10 bytes, got %d (%q)", len(got), got)
	}
	if !strings.HasSuffix(got, "…") {
		t.Fatalf("expected ellipsis suffix, got %q", got)
	}
	// Must be valid UTF-8 (4 bytes "🔥" + 3 bytes "…" = 7 bytes).
	if got != "🔥…" {
		t.Fatalf("expected %q, got %q", "🔥…", got)
	}

	// Exact fit should not truncate.
	if exact := EnforceBudget("hello", 5); exact != "hello" {
		t.Fatalf("expected untouched string, got %q", exact)
	}
}
