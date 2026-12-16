package cutover

import (
	"strings"
	"testing"
)

type stubVer struct {
	id     string
	digest map[string]int64
	routes []string
	pages  map[string]string
}

func (s *stubVer) VersionID() string             { return s.id }
func (s *stubVer) StateDigest() map[string]int64 { return s.digest }
func (s *stubVer) Routes() []string              { return s.routes }
func (s *stubVer) Render(path string) string     { return s.pages[path] }

func TestVerifyValidUpgrade(t *testing.T) {
	v1 := &stubVer{
		id:     "v1.0.0",
		digest: map[string]int64{"total_supply": 10000, "member_count": 42, "fee_bps": 25},
		routes: []string{"", "balances", "about"},
		pages:  map[string]string{"": "# v1", "balances": "ok", "about": "ok"},
	}
	v2 := &stubVer{
		id:     "v2.0.0",
		digest: map[string]int64{"total_supply": 10000, "member_count": 45, "fee_bps": 20},
		routes: []string{"", "balances", "about", "stats"},
		pages:  map[string]string{"": "# v2", "balances": "ok", "about": "ok", "stats": "ok"},
	}
	rules := []Rule{
		{Key: "total_supply", Kind: RuleExactMatch},
		{Key: "member_count", Kind: RuleNoDecrease},
		{Key: "fee_bps", Kind: RuleMaxValue, Threshold: 100},
		{Key: "balances", Kind: RuleRequiredRoute},
	}

	rep := Verify(v1, v2, rules)
	if !rep.Passed || rep.CheckedRules != 5 {
		t.Fatalf("expected PASS with 5 checks, got: %s", FormatReport(rep))
	}
}

func TestVerifyBlocksBrokenAndMissingKeys(t *testing.T) {
	v1 := &stubVer{
		id:     "v1.0.0",
		digest: map[string]int64{"total_supply": 10000, "member_count": 42, "fee_bps": 25},
		routes: []string{"", "balances"},
		pages:  map[string]string{"": "# v1", "balances": "ok"},
	}
	v2Bad := &stubVer{
		id:     "v2.0.0-broken",
		digest: map[string]int64{"total_supply": 9500, "fee_bps": 250},
		routes: []string{""},
		pages:  map[string]string{"": ""},
	}
	rules := []Rule{
		{Key: "total_supply", Kind: RuleExactMatch},
		{Key: "member_count", Kind: RuleNoDecrease},
		{Key: "fee_bps", Kind: RuleMaxValue, Threshold: 100},
		{Key: "balances", Kind: RuleRequiredRoute},
	}

	rep := Verify(v1, v2Bad, rules)
	if rep.Passed {
		t.Fatalf("expected broken v2 to be blocked")
	}
	if len(rep.Violations) != 5 {
		t.Fatalf("expected 5 violations (empty root + 4 rules), got %d: %s", len(rep.Violations), FormatReport(rep))
	}
	md := FormatReport(rep)
	for _, want := range []string{"BLOCKED", "9500", "MISSING", "250", "balances"} {
		if !strings.Contains(md, want) {
			t.Fatalf("expected %q in report:\n%s", want, md)
		}
	}
}

func TestVerifyNilAndEscapeMarkdown(t *testing.T) {
	rep := Verify(nil, nil, nil)
	if rep.Passed || len(rep.Violations) != 1 {
		t.Fatalf("expected nil green violation")
	}
	esc := EscapeMarkdown("<script>|bad|[x](y)\nline2")
	if strings.Contains(esc, "<script>") || strings.Contains(esc, "\n") {
		t.Fatalf("EscapeMarkdown failed to sanitize: %q", esc)
	}
}
