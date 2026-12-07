package sentinelrail

import "testing"

func defaultPolicy() Policy {
	return Policy{
		MaxPerTx:          2_000_000, // 2 GNOT
		EpochLimit:        5_000_000, // 5 GNOT
		EpochBlocks:       100,
		ApprovalThreshold: 500_000, // 0.5 GNOT instant
		CooldownBlocks:    5,
		StrictAllowlist:   true,
	}
}

func TestValidatePolicy(t *testing.T) {
	p := defaultPolicy()
	if err := ValidatePolicy(p); err != nil {
		t.Fatalf("expected valid policy, got %v", err)
	}

	bad := p
	bad.MaxPerTx = 6_000_000 // > EpochLimit
	if err := ValidatePolicy(bad); err == nil {
		t.Fatalf("expected error when MaxPerTx > EpochLimit")
	}

	bad2 := p
	bad2.ApprovalThreshold = 3_000_000 // > MaxPerTx
	if err := ValidatePolicy(bad2); err == nil {
		t.Fatalf("expected error when ApprovalThreshold > MaxPerTx")
	}

	bad3 := p
	bad3.EpochBlocks = 0
	if err := ValidatePolicy(bad3); err == nil {
		t.Fatalf("expected error when EpochBlocks == 0")
	}
}

func TestEvaluateSpendInstantAndEscalation(t *testing.T) {
	p := defaultPolicy()

	// Micro-spend under approval threshold -> ALLOW_INSTANT
	res := EvaluateSpend(p, EvalInput{
		AvailableBalance: 10_000_000,
		Amount:           400_000,
		CurrentHeight:    200,
		EpochStartHeight: 150,
		EpochSpent:       1_000_000,
		LastSpendHeight:  190,
		RecipientAllowed: true,
	})
	if res.Decision != DecisionAllowInstant {
		t.Fatalf("expected ALLOW_INSTANT, got %s (%s)", res.Decision, res.Reason)
	}
	if res.EpochSpentAfter != 1_400_000 {
		t.Fatalf("expected EpochSpentAfter=1400000, got %d", res.EpochSpentAfter)
	}
	if res.RiskScore <= 0 || res.RiskScore >= 40 {
		t.Fatalf("expected low risk score, got %d", res.RiskScore)
	}

	// Larger spend above approval threshold but within caps -> REQUIRE_APPROVAL
	res2 := EvaluateSpend(p, EvalInput{
		AvailableBalance: 10_000_000,
		Amount:           1_500_000,
		CurrentHeight:    200,
		EpochStartHeight: 150,
		EpochSpent:       1_000_000,
		LastSpendHeight:  190,
		RecipientAllowed: true,
	})
	if res2.Decision != DecisionRequireApproval {
		t.Fatalf("expected REQUIRE_APPROVAL, got %s", res2.Decision)
	}
	if res2.RiskScore < 40 {
		t.Fatalf("expected elevated risk score >= 40, got %d", res2.RiskScore)
	}
}

func TestEvaluateSpendRejections(t *testing.T) {
	p := defaultPolicy()
	base := EvalInput{
		AvailableBalance: 10_000_000,
		Amount:           300_000,
		CurrentHeight:    200,
		EpochStartHeight: 150,
		EpochSpent:       1_000_000,
		LastSpendHeight:  190,
		RecipientAllowed: true,
	}

	// Paused
	in := base
	in.Paused = true
	if r := EvaluateSpend(p, in); r.Decision != DecisionRejectPaused {
		t.Fatalf("expected REJECT_PAUSED, got %s", r.Decision)
	}

	// Invalid amount
	in = base
	in.Amount = 0
	if r := EvaluateSpend(p, in); r.Decision != DecisionRejectInvalidAmount {
		t.Fatalf("expected REJECT_INVALID_AMOUNT, got %s", r.Decision)
	}

	// Insufficient balance
	in = base
	in.AvailableBalance = 100_000
	if r := EvaluateSpend(p, in); r.Decision != DecisionRejectInsufficientBalance {
		t.Fatalf("expected REJECT_INSUFFICIENT_BALANCE, got %s", r.Decision)
	}

	// Allowlist violation
	in = base
	in.RecipientAllowed = false
	if r := EvaluateSpend(p, in); r.Decision != DecisionRejectAllowlist {
		t.Fatalf("expected REJECT_ALLOWLIST, got %s", r.Decision)
	}

	// Per-tx cap violation
	in = base
	in.Amount = 2_500_000
	if r := EvaluateSpend(p, in); r.Decision != DecisionRejectPerTxCap {
		t.Fatalf("expected REJECT_PER_TX_CAP, got %s", r.Decision)
	}

	// Cooldown violation
	in = base
	in.LastSpendHeight = 198 // only 2 blocks ago, need 5
	if r := EvaluateSpend(p, in); r.Decision != DecisionRejectCooldown {
		t.Fatalf("expected REJECT_COOLDOWN, got %s", r.Decision)
	}

	// Epoch cap violation
	in = base
	in.EpochSpent = 4_800_000
	if r := EvaluateSpend(p, in); r.Decision != DecisionRejectEpochCap {
		t.Fatalf("expected REJECT_EPOCH_CAP, got %s", r.Decision)
	}
}

func TestEvaluateSpendEpochRollover(t *testing.T) {
	p := defaultPolicy()
	// Previous epoch spent 4.9 GNOT at start=100; at height=200 (100+100), epoch rolls over to 0!
	res := EvaluateSpend(p, EvalInput{
		AvailableBalance: 10_000_000,
		Amount:           400_000,
		CurrentHeight:    200,
		EpochStartHeight: 100,
		EpochSpent:       4_900_000,
		LastSpendHeight:  190,
		RecipientAllowed: true,
	})
	if res.Decision != DecisionAllowInstant {
		t.Fatalf("expected rollover ALLOW_INSTANT, got %s (%s)", res.Decision, res.Reason)
	}
	if res.NextEpochStart != 200 || res.EpochSpentAfter != 400_000 {
		t.Fatalf("unexpected rollover state: start=%d spent=%d", res.NextEpochStart, res.EpochSpentAfter)
	}
}

func TestSplitAmountZeroDust(t *testing.T) {
	// Prime amount 1_000_003 split 3333 / 3333 / 3334 -> exact sum invariant!
	shares, err := SplitAmount(1_000_003, []int64{3333, 3333, 3334})
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	var sum int64
	for _, s := range shares {
		sum += s
	}
	if sum != 1_000_003 {
		t.Fatalf("dust lost! expected 1000003, got %d (%v)", sum, shares)
	}

	if _, err := SplitAmount(1000, []int64{5000, 4000}); err == nil {
		t.Fatalf("expected error for bps sum != 10000")
	}
}

func TestFormatHelpers(t *testing.T) {
	if got := FormatGNOT(1_250_000); got != "1.25 GNOT" {
		t.Fatalf("FormatGNOT(1250000) = %q", got)
	}
	if got := FormatGNOT(500); got != "0.0005 GNOT" {
		t.Fatalf("FormatGNOT(500) = %q", got)
	}
	if got := RenderBar(50, 100, 10); got != "[#####-----] 50%" {
		t.Fatalf("RenderBar = %q", got)
	}
	if got := RiskBadge(75); got != "HIGH (75/100)" {
		t.Fatalf("RiskBadge = %q", got)
	}
	if got := EscapeJSON("a\"b\nc"); got != `a\"b\nc` {
		t.Fatalf("EscapeJSON = %q", got)
	}
}
