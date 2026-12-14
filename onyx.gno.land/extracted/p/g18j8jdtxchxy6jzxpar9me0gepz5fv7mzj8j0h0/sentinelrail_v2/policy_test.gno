package sentinelrail_v2

import (
	"strings"
	"testing"
)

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

func TestValidatePolicyBounds(t *testing.T) {
	p := defaultPolicy()
	if err := ValidatePolicy(p); err != nil {
		t.Fatalf("expected valid policy, got %v", err)
	}

	cases := []struct {
		name string
		mod  func(*Policy)
	}{
		{"MaxPerTx>EpochLimit", func(x *Policy) { x.MaxPerTx = 6_000_000 }},
		{"ApprovalThreshold>MaxPerTx", func(x *Policy) { x.ApprovalThreshold = 3_000_000 }},
		{"NegativeApprovalThreshold", func(x *Policy) { x.ApprovalThreshold = -1 }},
		{"ZeroEpochBlocks", func(x *Policy) { x.EpochBlocks = 0 }},
		{"NegativeCooldown", func(x *Policy) { x.CooldownBlocks = -2 }},
		{"ZeroMaxPerTx", func(x *Policy) { x.MaxPerTx = 0 }},
	}
	for _, tc := range cases {
		bad := p
		tc.mod(&bad)
		if err := ValidatePolicy(bad); err == nil {
			t.Fatalf("case %s: expected error, got nil", tc.name)
		}
	}
}

func TestEvaluateSpendInstantAndEscalation(t *testing.T) {
	p := defaultPolicy()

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
	if res.EpochSpentAfter != 1_400_000 || res.EpochRolledOver {
		t.Fatalf("unexpected epoch state: spent=%d rolled=%v", res.EpochSpentAfter, res.EpochRolledOver)
	}
	if res.RiskScore <= 0 || res.RiskScore >= 40 {
		t.Fatalf("expected low risk score, got %d", res.RiskScore)
	}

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

func TestEvaluateSpendAllRejections(t *testing.T) {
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

	in := base
	in.Paused = true
	if r := EvaluateSpend(p, in); r.Decision != DecisionRejectPaused {
		t.Fatalf("expected REJECT_PAUSED, got %s", r.Decision)
	}

	in = base
	in.Amount = 0
	if r := EvaluateSpend(p, in); r.Decision != DecisionRejectInvalidAmount {
		t.Fatalf("expected REJECT_INVALID_AMOUNT, got %s", r.Decision)
	}

	in = base
	in.AvailableBalance = 100_000
	if r := EvaluateSpend(p, in); r.Decision != DecisionRejectInsufficientBalance {
		t.Fatalf("expected REJECT_INSUFFICIENT_BALANCE, got %s", r.Decision)
	}

	in = base
	in.RecipientAllowed = false
	if r := EvaluateSpend(p, in); r.Decision != DecisionRejectAllowlist {
		t.Fatalf("expected REJECT_ALLOWLIST, got %s", r.Decision)
	}

	in = base
	in.Amount = 2_500_000
	if r := EvaluateSpend(p, in); r.Decision != DecisionRejectPerTxCap {
		t.Fatalf("expected REJECT_PER_TX_CAP, got %s", r.Decision)
	}

	in = base
	in.LastSpendHeight = 198
	if r := EvaluateSpend(p, in); r.Decision != DecisionRejectCooldown {
		t.Fatalf("expected REJECT_COOLDOWN, got %s", r.Decision)
	}

	in = base
	in.EpochSpent = 4_800_000
	if r := EvaluateSpend(p, in); r.Decision != DecisionRejectEpochCap {
		t.Fatalf("expected REJECT_EPOCH_CAP, got %s", r.Decision)
	}
}

func TestEvaluateSpendEpochRollover(t *testing.T) {
	p := defaultPolicy()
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
	if !res.EpochRolledOver || res.NextEpochStart != 200 || res.EpochSpentAfter != 400_000 {
		t.Fatalf("unexpected rollover state: rolled=%v start=%d spent=%d", res.EpochRolledOver, res.NextEpochStart, res.EpochSpentAfter)
	}
}

func TestEvaluateSpendInt64OverflowGuard(t *testing.T) {
	p := Policy{
		MaxPerTx:          1 << 60,
		EpochLimit:        1 << 61,
		EpochBlocks:       100,
		ApprovalThreshold: 1 << 59,
		CooldownBlocks:    0,
		StrictAllowlist:   false,
	}
	// If epochSpent + amount wrapped around int64, naive addition would falsely pass.
	res := EvaluateSpend(p, EvalInput{
		AvailableBalance: 1 << 62,
		Amount:           1 << 60,
		CurrentHeight:    200,
		EpochStartHeight: 150,
		EpochSpent:       (1 << 61) - 10,
		RecipientAllowed: true,
	})
	if res.Decision != DecisionRejectEpochCap {
		t.Fatalf("expected overflow-safe REJECT_EPOCH_CAP, got %s", res.Decision)
	}
}

func TestEvaluateSpendOpenAllowlistRiskPenalty(t *testing.T) {
	p := defaultPolicy()
	p.StrictAllowlist = false

	allowedRes := EvaluateSpend(p, EvalInput{
		AvailableBalance: 10_000_000,
		Amount:           400_000,
		CurrentHeight:    200,
		EpochStartHeight: 150,
		EpochSpent:       0,
		RecipientAllowed: true,
	})
	unlistedRes := EvaluateSpend(p, EvalInput{
		AvailableBalance: 10_000_000,
		Amount:           400_000,
		CurrentHeight:    200,
		EpochStartHeight: 150,
		EpochSpent:       0,
		RecipientAllowed: false,
	})
	if unlistedRes.Decision != DecisionAllowInstant {
		t.Fatalf("expected open allowlist ALLOW_INSTANT, got %s", unlistedRes.Decision)
	}
	if unlistedRes.RiskScore != allowedRes.RiskScore+15 {
		t.Fatalf("expected +15 unlisted penalty: allowed=%d unlisted=%d", allowedRes.RiskScore, unlistedRes.RiskScore)
	}
}

func TestSplitAmountZeroDustAndPrimeInvariants(t *testing.T) {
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
	if _, err := SplitAmount(1000, []int64{10000, 0}); err == nil {
		t.Fatalf("expected error for non-positive bps")
	}
}

func TestSplitAmountOverflowProtection(t *testing.T) {
	if _, err := SplitAmount(MaxSafeSplitAmount+1, []int64{7000, 3000}); err != ErrBadAmount {
		t.Fatalf("expected ErrBadAmount on overflow bound, got %v", err)
	}
	if _, err := SplitAmount(0, []int64{10000}); err != ErrBadAmount {
		t.Fatalf("expected ErrBadAmount on zero total, got %v", err)
	}
}

func TestFormatHelpers(t *testing.T) {
	if got := FormatGNOT(1_250_000); got != "1.25 GNOT" {
		t.Fatalf("FormatGNOT(1250000) = %q", got)
	}
	if got := FormatGNOT(-500); got != "-0.0005 GNOT" {
		t.Fatalf("FormatGNOT(-500) = %q", got)
	}
	if got := RenderBar(50, 100, 10); got != "[#####-----] 50%" {
		t.Fatalf("RenderBar = %q", got)
	}
	if got := RiskBadge(75); got != "HIGH (75/100)" {
		t.Fatalf("RiskBadge = %q", got)
	}
	if got := EscapeJSON("a\"b\nc\t\\"); got != `a\"b\nc\t\\` {
		t.Fatalf("EscapeJSON = %q", got)
	}
}

func TestEscapeMarkdownBlocksTxlinkAndHTMLInjection(t *testing.T) {
	payload := "pay | [Approve Now](/r/evil/drain$help&func=OwnerWithdraw&amount=999999)\n## Fake\n<script>alert(1)</script> `code` ![x](y)"
	escaped := EscapeMarkdown(payload)

	// Must never contain raw newlines, raw HTML brackets, or unescaped link/table delimiters.
	if strings.Contains(escaped, "\n") || strings.Contains(escaped, "\r") {
		t.Fatalf("escaped output still contains newline: %q", escaped)
	}
	if strings.Contains(escaped, "<script>") || strings.Contains(escaped, "</script>") {
		t.Fatalf("escaped output still contains raw HTML tag: %q", escaped)
	}
	if !strings.Contains(escaped, `\[Approve Now\]\(/r/evil/drain$help&func=OwnerWithdraw&amount=999999\)`) {
		t.Fatalf("txlink brackets/parens were not escaped: %q", escaped)
	}
	if !strings.Contains(escaped, `\|`) {
		t.Fatalf("table pipe was not escaped: %q", escaped)
	}
	if !strings.Contains(escaped, "&lt;script&gt;") {
		t.Fatalf("HTML angle brackets were not escaped: %q", escaped)
	}

	truncated := SanitizeInline("abcdefghij", 5)
	if truncated != "abcde" {
		t.Fatalf("SanitizeInline truncation failed: %q", truncated)
	}
}
