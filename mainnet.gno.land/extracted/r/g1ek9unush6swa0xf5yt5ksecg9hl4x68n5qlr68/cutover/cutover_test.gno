package cutover

import (
	"strings"
	"testing"

	pcut "gno.land/p/g1ek9unush6swa0xf5yt5ksecg9hl4x68n5qlr68/cutover"
)

type mockVer struct {
	id     string
	digest map[string]int64
	routes []string
	pages  map[string]string
}

func (m mockVer) VersionID() string             { return m.id }
func (m mockVer) StateDigest() map[string]int64 { return m.digest }
func (m mockVer) Routes() []string              { return m.routes }
func (m mockVer) Render(path string) string     { return m.pages[path] }

func assertPanics(t *testing.T, name string, fn func()) {
	t.Helper()
	if r := revive(fn); r == nil {
		t.Fatalf("expected panic in %s, but did not panic", name)
	}
}

func TestFullLifecycleAndAdversarialGuards(cur realm, t *testing.T) {
	v1 := mockVer{
		id:     "v1.0.0",
		digest: map[string]int64{"supply": 10000, "members": 42, "fee_bps": 25},
		routes: []string{"", "balances"},
		pages:  map[string]string{"": "# V1", "balances": "bal-v1"},
	}
	v2Bad := mockVer{
		id:     "v2.0.0-broken",
		digest: map[string]int64{"supply": 9500, "members": 40, "fee_bps": 250},
		routes: []string{""},
		pages:  map[string]string{"": "# Bad"},
	}
	v2Good := mockVer{
		id:     "v2.0.0-valid",
		digest: map[string]int64{"supply": 10000, "members": 45, "fee_bps": 20},
		routes: []string{"", "balances", "stats"},
		pages:  map[string]string{"": "# V2", "balances": "bal-v2", "stats": "stats-v2"},
	}
	rules := []pcut.Rule{
		{Key: "supply", Kind: pcut.RuleExactMatch},
		{Key: "members", Kind: pcut.RuleNoDecrease},
		{Key: "fee_bps", Kind: pcut.RuleMaxValue, Threshold: 100},
		{Key: "balances", Kind: pcut.RuleRequiredRoute},
	}

	// Adversarial: invalid appID and nil version must panic
	assertPanics(t, "empty appID", func() { RegisterApp(cross(cur), "", v1, rules, false) })
	assertPanics(t, "slash appID", func() { RegisterApp(cross(cur), "a/b", v1, rules, false) })
	assertPanics(t, "nil blue", func() { RegisterApp(cross(cur), "x", nil, rules, false) })

	// Register app & verify duplicate hijack panics
	RegisterApp(cross(cur), "treasury", v1, rules, false)
	assertPanics(t, "duplicate app", func() { RegisterApp(cross(cur), "treasury", v1, rules, false) })

	// Adversarial: rollback with no Prev must panic
	assertPanics(t, "rollback without prev", func() { Rollback(cross(cur), "treasury") })

	// Stage nil / unknown promote must panic
	assertPanics(t, "stage nil", func() { StageVersion(cross(cur), "treasury", nil) })
	assertPanics(t, "promote unknown", func() { Promote(cross(cur), "treasury", "v9.9.9") })

	// Stage both Green candidates
	StageVersion(cross(cur), "treasury", v2Bad)
	StageVersion(cross(cur), "treasury", v2Good)

	// BRAKE: broken v2 blocked, active stays v1.0.0
	resBad := Promote(cross(cur), "treasury", "v2.0.0-broken")
	if !strings.Contains(resBad, "BLOCKED") || ActiveVersion("treasury") != "v1.0.0" {
		t.Fatalf("expected BLOCKED on v2Bad, got: %s", resBad)
	}

	// ACCELERATOR: valid v2 flips atomically on same permanent URL
	resGood := Promote(cross(cur), "treasury", "v2.0.0-valid")
	if !strings.Contains(resGood, "PASS") || ActiveVersion("treasury") != "v2.0.0-valid" {
		t.Fatalf("expected PASS on v2Good, got: %s", resGood)
	}
	if !strings.Contains(Render("app/treasury/stats"), "stats-v2") {
		t.Fatalf("expected /stats route after promotion")
	}

	// ROLLBACK: 1-tx restore to v1.0.0, then re-rollback toggles back to v2.0.0-valid
	if !strings.Contains(Rollback(cross(cur), "treasury"), "ROLLED_BACK") || ActiveVersion("treasury") != "v1.0.0" {
		t.Fatalf("rollback to v1 failed")
	}
	if !strings.Contains(Rollback(cross(cur), "treasury"), "ROLLED_BACK") || ActiveVersion("treasury") != "v2.0.0-valid" {
		t.Fatalf("re-rollback to v2 failed")
	}

	// Unauthorized caller hijack on private app must panic
	testing.SetOriginCaller(address("g1attacker0000000000000000000000000000000"))
	assertPanics(t, "unauthorized promote", func() { Promote(cross(cur), "treasury", "v2.0.0-valid") })
	assertPanics(t, "unauthorized rollback", func() { Rollback(cross(cur), "treasury") })

	// Audit log contains all decisions + dashboard contains clickable txlinks
	audit := Render("audit/treasury")
	for _, want := range []string{"REGISTERED", "STAGED", "REJECTED", "PROMOTED", "ROLLED_BACK"} {
		if !strings.Contains(audit, want) {
			t.Fatalf("missing %q in audit:\n%s", want, audit)
		}
	}
	if !strings.Contains(Render(""), "$help&func=Promote") {
		t.Fatalf("missing interactive txlink in dashboard")
	}
}
