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
	boardCommits = make(map[string]*BoardCommit)
	boardCommitIDs = nil
	totalRuns = 0
	totalClears = 0
	totalClearedSum = 0
	scanBuckets = make(map[int]*ScanBucket)
	trapKills = make(map[string]int)
	exitLedgers = make(map[string]*ExitFragilityRecord)
	exitLedgerAssets = nil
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

func TestBoardCommitAndRunTelemetry(cur realm, t *testing.T) {
	resetState()

	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	InitRoles(cross(cur), agentAddr)
	PreRegister(cross(cur), "bb-eth-bo-01", "bitbank ETH 1H 20H Breakout", "cmp_bo", "bitbank", 10000, 3000)

	testing.SetRealm(testing.NewUserRealm(agentAddr))
	CommitBoardSession(cross(cur), "latest", "deadbeef0123456789abcdef", "12/08 00:00..12/12 12:00")

	testing.SetRealm(testing.NewUserRealm(attackerAddr))
	if got := SubmitRun(cross(cur), "latest", 24, 6, "bb-eth-bo-01", "bb-eth-bo-01"); got != "RECORDED" {
		t.Fatalf("expected RECORDED, got %s", got)
	}
	if got := SubmitRun(cross(cur), "latest", 36, 6, "gmo-alt-guard-01", ""); got != "RECORDED" {
		t.Fatalf("expected RECORDED, got %s", got)
	}

	out := Render("")
	if !strings.Contains(out, "Live Board Commitments") || !strings.Contains(out, "deadbeef01234567") {
		t.Fatalf("missing board commitment in Render:\n%s", out)
	}
	if !strings.Contains(out, "Total Runs: **2**") || !strings.Contains(out, "Full Clears (36/36): **1**") {
		t.Fatalf("missing run telemetry in Render:\n%s", out)
	}
	if !strings.Contains(out, "| `bb-eth-bo-01` | 1 |") {
		t.Fatalf("missing tombstone trap count in Render:\n%s", out)
	}
}

func TestExitFragilityAndForcedFlowTriage(cur realm, t *testing.T) {
	resetState()

	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	InitRoles(cross(cur), agentAddr)
	PreRegister(cross(cur), "reth-exit-01", "rETH Standby Exit Guard", "cmp_reth", "gmo_coin", 10000, 3000)

	testing.SetRealm(testing.NewUserRealm(agentAddr))
	if res := SubmitVerification(cross(cur), "reth-exit-01", "digest_reth_01", 1, 300000, 25, 15, true, true); res != "VERIFIED" {
		t.Fatalf("expected VERIFIED, got %s", res)
	}

	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	PromoteToLive(cross(cur), "reth-exit-01")

	// Peacetime logging: healthy headroom (1200 bps), deep book ($2M), low hidden corr (4500 bps = 0.45)
	testing.SetRealm(testing.NewUserRealm(agentAddr))
	if status := RecordExitFragility(cross(cur), "rETH", 1200, 2000000, 4500, true); status != "STANDBY_OK" {
		t.Fatalf("expected STANDBY_OK, got %s", status)
	}

	// Type A: headline shock (-450 bps) with modest forced supply ($200k << $2M depth) & intact structure
	if tri := EvaluateForcedFlow(cross(cur), "rETH", "reth-exit-01", 200000, 450, true); tri != "TYPE_A_HEADLINE_PSEUDO:headline_overreaction_exit_intact" {
		t.Fatalf("expected Type A pseudo-failure, got %s", tri)
	}
	if strategies["reth-exit-01"].Status != StatusLive {
		t.Fatalf("Type A should NOT halt LIVE strategy, got %s", strategies["reth-exit-01"].Status)
	}

	// Peacetime fragility rises: hidden correlation > 0.70 (7600 bps = 0.76) -> FRAGILE_WATCH
	if status := RecordExitFragility(cross(cur), "rETH", 800, 1000000, 7600, true); status != "FRAGILE_WATCH" {
		t.Fatalf("expected FRAGILE_WATCH when hidden corr > 0.70, got %s", status)
	}

	// Type B: Forced Flow ($600k >= 50% of $1M depth) overlaps with hidden corr > 0.70 -> FATAL + auto-HALT
	if tri := EvaluateForcedFlow(cross(cur), "rETH", "reth-exit-01", 600000, 620, true); tri != "TYPE_B_STRUCTURAL_FATAL:hidden_corr_gt_070_exit_crunch" {
		t.Fatalf("expected Type B exit crunch, got %s", tri)
	}
	if strategies["reth-exit-01"].Status != StatusHalted {
		t.Fatalf("Type B must auto-HALT linked strategy, got %s", strategies["reth-exit-01"].Status)
	}

	// Render dashboard must expose Exit Fragility & Forced-Flow Triage table
	out := Render("")
	if !strings.Contains(out, "Exit Fragility & Forced-Flow Triage (Plan A)") || !strings.Contains(out, "**TYPE_B_STRUCTURAL_FATAL**") {
		t.Fatalf("missing Plan A triage table in Render:\n%s", out)
	}
}
