package cutover2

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

func (s stubVer) VersionID() string                                        { return s.id }
func (s stubVer) StateDigest() map[string]int64                            { return s.digest }
func (s stubVer) Routes() []string                                         { return s.routes }
func (s stubVer) Render(path string) string                                { return s.pages[path] }
func (s stubVer) Exec(cur realm, caller address, action, arg string) string { return action + ":" + arg }

func TestBankerCatchesLyingGreenVersion(t *testing.T) {
	blue := stubVer{
		id:     "v1.0.0",
		digest: map[string]int64{"total_supply": 10000},
		routes: []string{"", "balances"},
		pages:  map[string]string{"": "# Blue", "balances": "ok"},
	}
	// Lying green claims identical StateDigest, but real banker balance is 0 ugnot!
	lyingGreen := stubVer{
		id:     "v2.0.0-lying",
		digest: map[string]int64{"total_supply": 10000},
		routes: []string{"", "balances"},
		pages:  map[string]string{"": "# Lying Green", "balances": "ok"},
	}
	rules := []Rule{
		{Key: "total_supply", Kind: RuleExactMatch},
		{Key: "balances", Kind: RuleRequiredRoute},
		{Key: "ugnot", Kind: RuleExactBankerBalance},
	}

	rep := VerifyWithCoins(blue, lyingGreen, map[string]int64{"ugnot": 1000}, map[string]int64{"ugnot": 0}, rules)
	if rep.Passed {
		t.Fatalf("expected banker invariant to block lying green version")
	}
	if len(rep.Violations) != 1 || rep.Violations[0].Kind != RuleExactBankerBalance {
		t.Fatalf("unexpected violations: %+v", rep.Violations)
	}
	if !strings.Contains(FormatReport(rep), "unforgeable banker balance mismatch") {
		t.Fatalf("expected banker mismatch in formatted report")
	}
}

func TestBankerPassesWhenCoinsMatch(t *testing.T) {
	blue := stubVer{
		id:     "v1.0.0",
		digest: map[string]int64{"total_supply": 10000},
		routes: []string{"", "balances"},
		pages:  map[string]string{"": "# Blue", "balances": "ok"},
	}
	validGreen := stubVer{
		id:     "v2.0.0-valid",
		digest: map[string]int64{"total_supply": 10000},
		routes: []string{"", "balances", "stats"},
		pages:  map[string]string{"": "# Valid Green", "balances": "ok", "stats": "live"},
	}
	rules := []Rule{
		{Key: "total_supply", Kind: RuleExactMatch},
		{Key: "balances", Kind: RuleRequiredRoute},
		{Key: "ugnot", Kind: RuleMinBankerBalance},
	}

	rep := VerifyWithCoins(blue, validGreen, map[string]int64{"ugnot": 1000}, map[string]int64{"ugnot": 1000}, rules)
	if !rep.Passed || len(rep.Violations) != 0 {
		t.Fatalf("expected valid green to pass banker checks, got %+v", rep.Violations)
	}
}
