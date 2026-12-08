package policy

import "testing"

const (
	approvedToolAddr = "g1approvedtool00000000000000000000000000"
	approvedDEXAddr  = "g1approveddex000000000000000000000000000"
	attackerAddr     = "g1q6dfqcpkw3n6tgf6s269fcjw3qcqqyhn3rplxn"
)

func basePolicy() Policy {
	return Policy{
		MaxPerTx:          500000,  // 0.5 GNOT
		InstantCap:        200000,  // 0.2 GNOT instant; 0.2..0.5 queues for owner co-sign
		MaxPerWindow:      1000000, // 1.0 GNOT sliding window
		WindowBlocks:      100,
		CooldownBlocks:    5,
		ExpiresAtHeight:   1000,
		AllowedRecipients: []string{approvedToolAddr, approvedDEXAddr},
		RequireAllowlist:  true,
	}
}

func TestValidatePolicy(t *testing.T) {
	if err := ValidatePolicy(basePolicy()); err != nil {
		t.Fatalf("expected valid base policy, got %v", err)
	}

	cases := []struct {
		name   string
		mutate func(*Policy)
		want   error
	}{
		{"zero MaxPerTx", func(p *Policy) { p.MaxPerTx = 0 }, ErrInvalidMaxPerTx},
		{"negative MaxPerTx", func(p *Policy) { p.MaxPerTx = -10 }, ErrInvalidMaxPerTx},
		{"negative InstantCap", func(p *Policy) { p.InstantCap = -1 }, ErrInvalidInstantCap},
		{"InstantCap > MaxPerTx", func(p *Policy) { p.InstantCap = p.MaxPerTx + 1 }, ErrInvalidInstantCap},
		{"MaxPerWindow < MaxPerTx", func(p *Policy) { p.MaxPerWindow = p.MaxPerTx - 1 }, ErrInvalidMaxPerWindow},
		{"zero WindowBlocks", func(p *Policy) { p.WindowBlocks = 0 }, ErrInvalidWindowBlocks},
		{"negative CooldownBlocks", func(p *Policy) { p.CooldownBlocks = -1 }, ErrInvalidCooldownBlocks},
		{"negative ExpiresAtHeight", func(p *Policy) { p.ExpiresAtHeight = -5 }, ErrInvalidExpiresAtHeight},
		{"empty recipient entry", func(p *Policy) { p.AllowedRecipients = []string{approvedToolAddr, "   "} }, ErrEmptyRecipientEntry},
	}

	for _, tc := range cases {
		p := basePolicy()
		tc.mutate(&p)
		err := ValidatePolicy(p)
		if err != tc.want {
			t.Errorf("%s: got err=%v, want %v", tc.name, err, tc.want)
		}
	}
}

func TestHappyPathAndTwoTierCoSign(t *testing.T) {
	p := basePolicy()
	var w WindowState
	ctx := SessionContext{}

	// 1. Exact InstantCap boundary (0.2 GNOT) -> instant OK.
	v := EvaluateSpend(p, w, 5000000, false, 10, ctx, approvedToolAddr, 200000)
	if !v.Allowed || v.RequiresApproval || v.Code != CodeOK {
		t.Fatalf("expected instant OK at InstantCap boundary, got %+v", v)
	}
	if v.RemainingInWindow != 800000 {
		t.Fatalf("expected 800000 remaining, got %d", v.RemainingInWindow)
	}

	// 2. Between InstantCap and MaxPerTx (0.35 GNOT) -> NEEDS_APPROVAL (2-tier co-sign).
	v2 := EvaluateSpend(p, w, 5000000, false, 10, ctx, approvedToolAddr, 350000)
	if !v2.Allowed || !v2.RequiresApproval || v2.Code != CodeNeedsApproval {
		t.Fatalf("expected NEEDS_APPROVAL for 350000, got %+v", v2)
	}

	// 3. Exact MaxPerTx boundary (0.5 GNOT) -> NEEDS_APPROVAL when InstantCap < MaxPerTx.
	v3 := EvaluateSpend(p, w, 5000000, false, 10, ctx, approvedToolAddr, 500000)
	if !v3.Allowed || !v3.RequiresApproval || v3.Code != CodeNeedsApproval {
		t.Fatalf("expected NEEDS_APPROVAL at MaxPerTx boundary, got %+v", v3)
	}

	// 4. MaxPerTx + 1 (0.500001 GNOT) -> hard blocked ERR_TX_CAP.
	v4 := EvaluateSpend(p, w, 5000000, false, 10, ctx, approvedToolAddr, 500001)
	if v4.Allowed || v4.Code != CodeTxCapExceeded {
		t.Fatalf("expected ERR_TX_CAP, got %+v", v4)
	}

	// 5. InstantCap == 0 disables 2-tier queue; exact MaxPerTx executes instantly.
	p.InstantCap = 0
	v5 := EvaluateSpend(p, w, 5000000, false, 10, ctx, approvedToolAddr, 500000)
	if !v5.Allowed || v5.RequiresApproval || v5.Code != CodeOK {
		t.Fatalf("expected instant OK when InstantCap==0, got %+v", v5)
	}
}

func TestVaultFrozenAndKeyRevokedPriority(t *testing.T) {
	p := basePolicy()
	var w WindowState

	// Frozen vault blocks even a perfectly valid spend.
	v := EvaluateSpend(p, w, 5000000, true, 10, SessionContext{}, approvedToolAddr, 100000)
	if v.Allowed || v.Code != CodeVaultFrozen {
		t.Fatalf("expected ERR_FROZEN, got %+v", v)
	}

	// Revoked key blocks permanently.
	p.Revoked = true
	v2 := EvaluateSpend(p, w, 5000000, false, 10, SessionContext{}, approvedToolAddr, 100000)
	if v2.Allowed || v2.Code != CodeKeyRevoked {
		t.Fatalf("expected ERR_REVOKED, got %+v", v2)
	}
}

func TestNativeGnoSessionEnforcement(t *testing.T) {
	p := basePolicy()
	p.RequireNativeSession = true
	var w WindowState

	// Non-session call must be rejected.
	v := EvaluateSpend(p, w, 5000000, false, 10, SessionContext{IsNativeSession: false}, approvedToolAddr, 100000)
	if v.Allowed || v.Code != CodeNativeSessionRequired {
		t.Fatalf("expected ERR_NATIVE_SESSION_REQUIRED, got %+v", v)
	}

	// Valid native session key passes.
	validCtx := SessionContext{
		IsNativeSession: true,
		SessionPubKey:   "g1sessionpub0000000000000000000000000000",
		NativeExpiresAt: 1800000000,
		CurrentUnixTime: 1799999999,
	}
	v2 := EvaluateSpend(p, w, 5000000, false, 10, validCtx, approvedToolAddr, 100000)
	if !v2.Allowed || v2.Code != CodeOK {
		t.Fatalf("expected OK for valid native session, got %+v", v2)
	}

	// Expired native session unix timestamp must be rejected.
	expiredCtx := validCtx
	expiredCtx.CurrentUnixTime = 1800000000
	v3 := EvaluateSpend(p, w, 5000000, false, 10, expiredCtx, approvedToolAddr, 100000)
	if v3.Allowed || v3.Code != CodeExpired {
		t.Fatalf("expected ERR_EXPIRED for expired native session timestamp, got %+v", v3)
	}
}

func TestHeightExpiryExactBoundary(t *testing.T) {
	p := basePolicy()
	p.ExpiresAtHeight = 500
	var w WindowState

	// Height 499 -> allowed.
	v := EvaluateSpend(p, w, 5000000, false, 499, SessionContext{}, approvedToolAddr, 100000)
	if !v.Allowed || v.Code != CodeOK {
		t.Fatalf("expected OK at height 499, got %+v", v)
	}

	// Height 500 -> expired.
	v2 := EvaluateSpend(p, w, 5000000, false, 500, SessionContext{}, approvedToolAddr, 100000)
	if v2.Allowed || v2.Code != CodeExpired {
		t.Fatalf("expected ERR_EXPIRED at height 500, got %+v", v2)
	}
}

func TestInvalidAmountsAndVaultBalance(t *testing.T) {
	p := basePolicy()
	var w WindowState

	for _, bad := range []int64{0, -1, -999999} {
		v := EvaluateSpend(p, w, 5000000, false, 10, SessionContext{}, approvedToolAddr, bad)
		if v.Allowed || v.Code != CodeInvalidAmount {
			t.Fatalf("amount %d: expected ERR_INVALID_AMOUNT, got %+v", bad, v)
		}
	}

	// Vault balance lower than spend -> ERR_INSUFFICIENT_BALANCE.
	v := EvaluateSpend(p, w, 99999, false, 10, SessionContext{}, approvedToolAddr, 100000)
	if v.Allowed || v.Code != CodeInsufficientBalance {
		t.Fatalf("expected ERR_INSUFFICIENT_BALANCE, got %+v", v)
	}
}

func TestFailClosedAllowlist(t *testing.T) {
	p := basePolicy()
	var w WindowState

	// Unapproved attacker address blocked!
	v := EvaluateSpend(p, w, 5000000, false, 10, SessionContext{}, attackerAddr, 100000)
	if v.Allowed || v.Code != CodeRecipientDenied {
		t.Fatalf("expected ERR_RECIPIENT_DENIED for attacker, got %+v", v)
	}

	// Fail-closed: empty allowlist with RequireAllowlist == true denies EVERYONE.
	p.AllowedRecipients = nil
	v2 := EvaluateSpend(p, w, 5000000, false, 10, SessionContext{}, approvedToolAddr, 100000)
	if v2.Allowed || v2.Code != CodeRecipientDenied {
		t.Fatalf("expected fail-closed ERR_RECIPIENT_DENIED on empty allowlist, got %+v", v2)
	}

	// Open mode (RequireAllowlist == false) permits any non-empty recipient, still rejects empty string.
	p.RequireAllowlist = false
	v3 := EvaluateSpend(p, w, 5000000, false, 10, SessionContext{}, attackerAddr, 100000)
	if !v3.Allowed || v3.Code != CodeOK {
		t.Fatalf("expected OK when RequireAllowlist==false, got %+v", v3)
	}
	v4 := EvaluateSpend(p, w, 5000000, false, 10, SessionContext{}, "   ", 100000)
	if v4.Allowed || v4.Code != CodeRecipientDenied {
		t.Fatalf("expected ERR_RECIPIENT_DENIED for blank recipient, got %+v", v4)
	}
}

func TestCooldownExactBoundary(t *testing.T) {
	p := basePolicy()
	p.CooldownBlocks = 5
	var w WindowState

	// First spend at block 20 succeeds.
	v1 := EvaluateSpend(p, w, 5000000, false, 20, SessionContext{}, approvedToolAddr, 100000)
	if !v1.Allowed {
		t.Fatalf("first spend failed: %+v", v1)
	}
	ApplySpend(p, &w, 20, 100000)

	// Block 24 (only 4 blocks elapsed) -> blocked with CooldownRemaining == 1.
	v2 := EvaluateSpend(p, w, 4900000, false, 24, SessionContext{}, approvedToolAddr, 100000)
	if v2.Allowed || v2.Code != CodeCooldown || v2.CooldownRemaining != 1 {
		t.Fatalf("expected ERR_COOLDOWN with 1 block remaining at height 24, got %+v", v2)
	}

	// Block 25 (exact 5 blocks elapsed) -> allowed!
	v3 := EvaluateSpend(p, w, 4900000, false, 25, SessionContext{}, approvedToolAddr, 100000)
	if !v3.Allowed || v3.Code != CodeOK {
		t.Fatalf("expected OK at exact cooldown unlock height 25, got %+v", v3)
	}
}

// Signature Security Test:
// Proves Ochyro's weighted two-bucket sliding window completely blocks the
// classic 200% epoch-boundary double-drain attack!
func TestSlidingWindowBlocks200PercentBoundaryDoubleDrain(t *testing.T) {
	p := Policy{
		MaxPerTx:          1000000, // 1.0 GNOT
		InstantCap:        0,
		MaxPerWindow:      1000000, // 1.0 GNOT per 100 blocks
		WindowBlocks:      100,
		CooldownBlocks:    0,
		ExpiresAtHeight:   0,
		AllowedRecipients: []string{approvedToolAddr},
		RequireAllowlist:  true,
	}
	var w WindowState

	// Attacker spends 100% of window cap at block 99 (last block of epoch 0).
	v0 := EvaluateSpend(p, w, 10000000, false, 99, SessionContext{}, approvedToolAddr, 1000000)
	if !v0.Allowed {
		t.Fatalf("initial spend at block 99 should succeed: %+v", v0)
	}
	ApplySpend(p, &w, 99, 1000000)

	// Block 100 (start of epoch 1): naive fixed-window resets to 0 and lets attacker
	// steal another 100% (200% in 2 blocks!). Ochyro MUST block it!
	v100 := EvaluateSpend(p, w, 9000000, false, 100, SessionContext{}, approvedToolAddr, 1)
	if v100.Allowed || v100.Code != CodeWindowCapExceeded {
		t.Fatalf("DOUBLE-DRAIN VULNERABILITY at block 100! got %+v", v100)
	}

	// Block 101: elapsed=1, prevWeight=99/100 -> effective=990000, remaining=10000.
	// Attempting 10001 MUST fail; attempting 10000 MUST succeed!
	v101Bad := EvaluateSpend(p, w, 9000000, false, 101, SessionContext{}, approvedToolAddr, 10001)
	if v101Bad.Allowed || v101Bad.Code != CodeWindowCapExceeded {
		t.Fatalf("expected ERR_WINDOW_CAP for 10001 at block 101, got %+v", v101Bad)
	}
	v101Good := EvaluateSpend(p, w, 9000000, false, 101, SessionContext{}, approvedToolAddr, 10000)
	if !v101Good.Allowed || v101Good.Code != CodeOK {
		t.Fatalf("expected OK for exact unlocked 10000 at block 101, got %+v", v101Good)
	}

	// Block 150 (halfway through epoch 1): 50% unlocked (500000).
	v150 := EvaluateSpend(p, w, 9000000, false, 150, SessionContext{}, approvedToolAddr, 500000)
	if !v150.Allowed || v150.EffectiveWindow != 500000 {
		t.Fatalf("expected 500000 unlocked at block 150, got %+v", v150)
	}

	// Block 200 (epoch 2, full window elapsed): 100% unlocked (effective == 0).
	v200 := EvaluateSpend(p, w, 9000000, false, 200, SessionContext{}, approvedToolAddr, 1000000)
	if !v200.Allowed || v200.EffectiveWindow != 0 {
		t.Fatalf("expected full reset at block 200, got %+v", v200)
	}
}

func TestOverflowSafeArithmetic(t *testing.T) {
	// Test mulDivCeil with huge values near MaxInt64 (where a*b overflows int64 & uint64!).
	bigA := maxInt64 - 7
	d := int64(1000000007)
	b := d - 1
	res := mulDivCeil(bigA, b, d)
	if res <= 0 || res > bigA {
		t.Fatalf("mulDivCeil overflowed or out of bounds: got %d (bigA=%d)", res, bigA)
	}

	// Exact ceiling check: ceil(10 * 1 / 3) == 4 (fail-closed round up).
	if got := mulDivCeil(10, 1, 3); got != 4 {
		t.Fatalf("expected ceil(10/3)=4, got %d", got)
	}

	// safeAdd catches overflow cleanly.
	if _, ok := safeAdd(maxInt64, 1); ok {
		t.Fatalf("safeAdd failed to catch MaxInt64 + 1 overflow")
	}

	// EvaluateSpend with huge MaxPerWindow + near-MaxInt64 spend never wraps negative.
	p := Policy{
		MaxPerTx:          maxInt64,
		MaxPerWindow:      maxInt64,
		WindowBlocks:      100,
		AllowedRecipients: []string{approvedToolAddr},
		RequireAllowlist:  true,
	}
	w := WindowState{
		CurrentEpoch:      1,
		CurrentEpochSpent: maxInt64 - 50,
		SpendCount:        1,
	}
	v := EvaluateSpend(p, w, maxInt64, false, 150, SessionContext{}, approvedToolAddr, 100)
	if v.Allowed || v.Code != CodeWindowCapExceeded {
		t.Fatalf("expected ERR_WINDOW_CAP on overflow projection, got %+v", v)
	}
}

func Test1000BlockSlidingWindowInvariantSweep(t *testing.T) {
	p := Policy{
		MaxPerTx:          250000,
		InstantCap:        0,
		MaxPerWindow:      1000000,
		WindowBlocks:      50,
		CooldownBlocks:    2,
		AllowedRecipients: []string{approvedToolAddr},
		RequireAllowlist:  true,
	}
	var w WindowState
	balance := int64(1000000000)

	// Deterministic pseudo-random spend amounts across 1,000 consecutive blocks.
	attempts := []int64{170000, 250000, 90000, 240000, 130000, 200000, 50000}
	var executed int64

	for h := int64(1); h <= 1000; h++ {
		amt := attempts[int(h)%len(attempts)]
		v := EvaluateSpend(p, w, balance, false, h, SessionContext{}, approvedToolAddr, amt)
		if v.Allowed {
			if amt > p.MaxPerTx {
				t.Fatalf("block %d: invariant violated — amt %d > MaxPerTx %d", h, amt, p.MaxPerTx)
			}
			if v.EffectiveWindow+amt > p.MaxPerWindow {
				t.Fatalf("block %d: invariant violated — effective(%d)+amt(%d) > MaxPerWindow(%d)",
					h, v.EffectiveWindow, amt, p.MaxPerWindow)
			}
			ApplySpend(p, &w, h, amt)
			balance -= amt
			executed++

			postEffective := EffectiveWindowSpend(p, w, h)
			if postEffective > p.MaxPerWindow {
				t.Fatalf("block %d: post-spend EffectiveWindowSpend %d exceeded MaxPerWindow %d",
					h, postEffective, p.MaxPerWindow)
			}
		}
	}

	if executed == 0 {
		t.Fatalf("expected non-zero executed spends across 1000 blocks")
	}
	// Across 1,000 blocks (20 windows of 50 blocks), total spent must stay well within 21 * MaxPerWindow.
	if w.TotalSpent > 21*p.MaxPerWindow {
		t.Fatalf("total spent %d exceeded theoretical upper bound %d", w.TotalSpent, 21*p.MaxPerWindow)
	}
}

func TestHelpersAndDefensiveClone(t *testing.T) {
	parsed := ParseRecipientsCSV("  " + approvedToolAddr + " , , " + approvedDEXAddr + ", " + approvedToolAddr + " ")
	if len(parsed) != 2 || parsed[0] != approvedToolAddr || parsed[1] != approvedDEXAddr {
		t.Fatalf("unexpected ParseRecipientsCSV output: %v", parsed)
	}
	if got := FormatGNOT(500000); got != "0.500000 GNOT (500000ugnot)" {
		t.Fatalf("unexpected FormatGNOT(500000): %s", got)
	}
	if got := FormatGNOT(2000005); got != "2.000005 GNOT (2000005ugnot)" {
		t.Fatalf("unexpected FormatGNOT(2000005): %s", got)
	}

	orig := basePolicy()
	cp := orig.Clone()
	cp.AllowedRecipients[0] = attackerAddr
	if orig.AllowedRecipients[0] != approvedToolAddr {
		t.Fatalf("Clone() did not defensively copy AllowedRecipients slice")
	}
}
