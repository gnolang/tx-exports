package croftkit

import (
	"strings"
	"testing"
)

func TestSafeV2_H07_M08_M09_R07_Hardening(t *testing.T) {
	// H-07: ValidateHTTPSURL rejects backtick, pipe, C1 controls, invisible/unicode whitespace, &#x24;help
	badURLs := []string{
		"https://example.com/`break`",
		"https://example.com/a|b",
		"https://example.com/\u00a0space",
		"https://example.com/\u200bzwsp",
		"https://example.com/\u202ebidi",
		"https://example.com/\u0085c1",
		"https://gno.land/r/foo&#x24;help&func=Drain",
	}
	for _, u := range badURLs {
		if _, err := ValidateHTTPSURL(u); err == nil {
			t.Errorf("H-07: expected ValidateHTTPSURL(%q) to fail", u)
		}
	}
	if host, err := ValidateHTTPSURL("https://gno.land/r/demo/page"); err != nil || host != "gno.land" {
		t.Errorf("H-07: valid URL rejected: host=%q err=%v", host, err)
	}

	// M-08: &#x24;help and <!-- neutralized, and blocked-txlink has no square brackets
	out := SanitizeForTier("Check /r/x&#x24;help and <!-- hidden -->", TierVerified, "test.w")
	if strings.Contains(out, "&#x24;help") || strings.Contains(out, "<!--") || strings.Contains(out, "[blocked-txlink]") {
		t.Errorf("M-08: unsafe token survived in TierVerified output: %q", out)
	}
	if !strings.Contains(out, "blocked-txlink") {
		t.Errorf("M-08: expected blocked-txlink replacement, got %q", out)
	}

	// M-09: Pre-cap / halving loop keeps output <= budget even under 4x '<' -> '&lt;' expansion
	big := strings.Repeat("<script>x</script> ", 200)
	verOut := SanitizeForTier(big, TierVerified, "test.w")
	if len(verOut) > BudgetVerified {
		t.Errorf("M-09: TierVerified output exceeded budget (%d > %d)", len(verOut), BudgetVerified)
	}
	expand4x := strings.Repeat("<", BudgetVerified)
	ver4x := SanitizeForTier(expand4x, TierVerified, "test.w")
	if len(ver4x) > BudgetVerified {
		t.Errorf("M-09: 4x entity-expanded TierVerified exceeded budget (%d > %d)", len(ver4x), BudgetVerified)
	}

	// R-07: croftfile.Parse rejects tab in title:
	if _, err := Parse("title: Bad\tTitle\n"); err == nil {
		t.Errorf("R-07: expected croftfile.Parse to reject tab in title:")
	}
}
