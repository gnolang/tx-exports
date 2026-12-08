package botguard

import (
	"strings"
	"testing"
)

const (
	ownerAddr    = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	agentAddr    = address("g1us8428u2a5satrlxzagqqa5m6vmuze025anjlj")
	attackerAddr = address("g127j32325k27k27k27k27k27k27k27k27k27k27")
)

func resetState() {
	owner = ""
	botAgent = ""
	strategies = make(map[string]*StrategyRecord)
	strategyIDs = nil
}

func assertPanicsWith(t *testing.T, expected string, fn func()) {
	t.Helper()
	r := revive(fn)
	if r == nil {
		t.Fatalf("expected panic %q, but did not panic", expected)
	}
	got := ""
	switch v := r.(type) {
	case string:
		got = v
	case error:
		got = v.Error()
	}
	if !strings.Contains(got, expected) {
		t.Fatalf("expected panic containing %q, got %q", expected, got)
	}
}

func TestFullLifecycleAndCircuitBreaker(cur realm, t *testing.T) {
	resetState()

	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	InitRoles(cross(cur), agentAddr)
	PreRegister(cross(cur), "strat-01", "GMO Alt Spread v1", "cmp_sha256_abc", "gmo_coin", 10000, 3000)

	testing.SetRealm(testing.NewUserRealm(agentAddr))
	res := SubmitVerification(cross(cur), "strat-01", "digest_0123456789abcdef", 2, 450000, 35, 14, true, true)
	if res != "VERIFIED" {
		t.Fatalf("expected VERIFIED, got %s", res)
	}

	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	PromoteToLive(cross(cur), "strat-01")

	testing.SetRealm(testing.NewUserRealm(agentAddr))
	if got := RecordExecution(cross(cur), "strat-01", "gmo_coin", 5000, -1200); got != "OK" {
		t.Fatalf("expected OK, got %s", got)
	}

	// Cumulative loss crosses MaxDailyLoss (3000) -> circuit breaker halts strategy
	if got := RecordExecution(cross(cur), "strat-01", "gmo_coin", 5000, -2000); got != "HALTED:circuit_breaker_triggered" {
		t.Fatalf("expected HALTED, got %s", got)
	}

	out := Render("")
	if !strings.Contains(out, "**HALTED**") || !strings.Contains(out, "GMO Alt Spread v1") {
		t.Fatalf("unexpected render output:\n%s", out)
	}

	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	ResetDailyLimits(cross(cur), "strat-01", true)

	testing.SetRealm(testing.NewUserRealm(agentAddr))
	if got := RecordExecution(cross(cur), "strat-01", "gmo_coin", 3000, 400); got != "OK" {
		t.Fatalf("expected OK after reset, got %s", got)
	}
}

func TestDeflatedEValueTombstonesLuckyBacktest(cur realm, t *testing.T) {
	resetState()

	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	InitRoles(cross(cur), agentAddr)
	PreRegister(cross(cur), "strat-lucky", "Overfit 10-Trial Bot", "cmp_sha256_xyz", "bitbank", 10000, 3000)

	testing.SetRealm(testing.NewUserRealm(agentAddr))
	res := SubmitVerification(cross(cur), "strat-lucky", "digest_lucky", 10, 500000, 40, 12, true, true)
	if res != "TOMBSTONED:insufficient_deflated_e_value" {
		t.Fatalf("expected TOMBSTONED:insufficient_deflated_e_value, got %s", res)
	}

	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	assertPanicsWith(t, "only VERIFIED strategies can be promoted to LIVE", func() {
		PromoteToLive(cross(cur), "strat-lucky")
	})
}

func TestSecurityGuardsRejectUnauthorizedAndPolicyViolations(cur realm, t *testing.T) {
	resetState()

	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	InitRoles(cross(cur), agentAddr)
	PreRegister(cross(cur), "strat-sec", "Strict Policy Bot", "cmp_sec", "gmo_coin", 10000, 3000)

	testing.SetRealm(testing.NewUserRealm(agentAddr))
	SubmitVerification(cross(cur), "strat-sec", "digest_sec", 1, 250000, 20, 10, true, true)
	assertPanicsWith(t, "unauthorized: owner only", func() {
		PromoteToLive(cross(cur), "strat-sec")
	})

	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	PromoteToLive(cross(cur), "strat-sec")

	testing.SetRealm(testing.NewUserRealm(attackerAddr))
	assertPanicsWith(t, "unauthorized: owner or botAgent only", func() {
		RecordExecution(cross(cur), "strat-sec", "gmo_coin", 1000, 0)
	})

	testing.SetRealm(testing.NewUserRealm(agentAddr))
	assertPanicsWith(t, "venue rejected by allowlist", func() {
		RecordExecution(cross(cur), "strat-sec", "rogue_dex", 1000, 0)
	})

	assertPanicsWith(t, "notional exceeds per-trade cap", func() {
		RecordExecution(cross(cur), "strat-sec", "gmo_coin", 15000, 0)
	})
}
