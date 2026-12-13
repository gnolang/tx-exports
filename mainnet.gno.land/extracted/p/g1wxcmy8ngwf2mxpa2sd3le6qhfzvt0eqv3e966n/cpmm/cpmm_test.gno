package cpmm

import "testing"

func TestNewPoolBalancedAndSkewed(t *testing.T) {
	// 50/50 balanced pool
	p, cy, cn, err := NewPool(10_000_000, 5000, 100)
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if p.YesReserve != 10_000_000 || p.NoReserve != 10_000_000 {
		t.Fatalf("expected 10M/10M reserves, got %d/%d", p.YesReserve, p.NoReserve)
	}
	if cy != 0 || cn != 0 {
		t.Fatalf("expected 0 surplus on balanced pool, got yes=%d no=%d", cy, cn)
	}
	if got := p.ProbYesBps(); got != 5000 {
		t.Fatalf("expected prob 5000, got %d", got)
	}

	// 75% YES skewed pool -> exact 1:1 collateralization with creator YES surplus
	p75, cy75, cn75, err := NewPool(10_000_000, 7500, 100)
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if p75.YesReserve+cy75 != 10_000_000 || p75.NoReserve+cn75 != 10_000_000 {
		t.Fatalf("collateral invariant violated: yes=%d+%d, no=%d+%d", p75.YesReserve, cy75, p75.NoReserve, cn75)
	}
	if cn75 != 0 || cy75 <= 0 {
		t.Fatalf("expected positive creator YES surplus, got yes=%d no=%d", cy75, cn75)
	}
	prob75 := p75.ProbYesBps()
	if prob75 < 7499 || prob75 > 7501 {
		t.Fatalf("expected ~7500 bps, got %d", prob75)
	}

	// 20% YES skewed pool -> creator NO surplus
	p20, cy20, cn20, err := NewPool(10_000_000, 2000, 100)
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if p20.YesReserve+cy20 != 10_000_000 || p20.NoReserve+cn20 != 10_000_000 {
		t.Fatalf("collateral invariant violated: yes=%d+%d, no=%d+%d", p20.YesReserve, cy20, p20.NoReserve, cn20)
	}
	if cy20 != 0 || cn20 <= 0 {
		t.Fatalf("expected positive creator NO surplus, got yes=%d no=%d", cy20, cn20)
	}
	prob20 := p20.ProbYesBps()
	if prob20 < 1999 || prob20 > 2001 {
		t.Fatalf("expected ~2000 bps, got %d", prob20)
	}

	// Validation errors
	if _, _, _, err := NewPool(0, 5000, 100); err != ErrInvalidSeed {
		t.Fatalf("expected ErrInvalidSeed, got %v", err)
	}
	if _, _, _, err := NewPool(1_000_000, 100, 100); err != ErrInvalidProb {
		t.Fatalf("expected ErrInvalidProb, got %v", err)
	}
	if _, _, _, err := NewPool(1_000_000, 5000, 600); err != ErrInvalidFee {
		t.Fatalf("expected ErrInvalidFee, got %v", err)
	}
}

func TestBuyAndSellSolvencyInvariant(t *testing.T) {
	seed := int64(10_000_000)
	p, userYes, userNo, err := NewPool(seed, 6000, 100)
	if err != nil {
		t.Fatalf("NewPool failed: %v", err)
	}
	collateral := seed
	feesAccrued := int64(0)

	assertInvariants := func(label string, prevK u128, hasPrev bool) u128 {
		curK := u128Mul(uint64(p.YesReserve), uint64(p.NoReserve))
		if hasPrev && u128Cmp(curK, prevK) < 0 {
			t.Fatalf("%s: invariant k decreased", label)
		}
		if p.YesReserve+userYes != collateral {
			t.Fatalf("%s: YES conservation broken: pool=%d + user=%d != collateral=%d", label, p.YesReserve, userYes, collateral)
		}
		if p.NoReserve+userNo != collateral {
			t.Fatalf("%s: NO conservation broken: pool=%d + user=%d != collateral=%d", label, p.NoReserve, userNo, collateral)
		}
		return curK
	}

	k := assertInvariants("init", u128{}, false)

	// QuoteBuy must match ApplyBuy exactly
	qShares, qFee, qProb, err := p.QuoteBuy(true, 2_500_000)
	if err != nil {
		t.Fatalf("QuoteBuy failed: %v", err)
	}
	shares, fee, err := p.ApplyBuy(true, 2_500_000)
	if err != nil {
		t.Fatalf("ApplyBuy failed: %v", err)
	}
	if shares != qShares || fee != qFee || p.ProbYesBps() != qProb {
		t.Fatalf("quote/apply mismatch on buy YES")
	}
	userYes += shares
	collateral += 2_500_000 - fee
	feesAccrued += fee
	k = assertInvariants("buy YES", k, true)

	// Buy NO
	sharesNo, feeNo, err := p.ApplyBuy(false, 4_000_000)
	if err != nil {
		t.Fatalf("ApplyBuy NO failed: %v", err)
	}
	userNo += sharesNo
	collateral += 4_000_000 - feeNo
	feesAccrued += feeNo
	k = assertInvariants("buy NO", k, true)

	// QuoteSell must match ApplySell
	sellAmt := shares / 2
	qPay, qSFee, qSProb, err := p.QuoteSell(true, sellAmt)
	if err != nil {
		t.Fatalf("QuoteSell failed: %v", err)
	}
	pay, sFee, err := p.ApplySell(true, sellAmt)
	if err != nil {
		t.Fatalf("ApplySell failed: %v", err)
	}
	if pay != qPay || sFee != qSFee || p.ProbYesBps() != qSProb {
		t.Fatalf("quote/apply mismatch on sell YES")
	}
	userYes -= sellAmt
	collateral -= (pay + sFee)
	feesAccrued += sFee
	k = assertInvariants("sell YES", k, true)

	// Sell NO
	sellNoAmt := sharesNo / 3
	payNo, sFeeNo, err := p.ApplySell(false, sellNoAmt)
	if err != nil {
		t.Fatalf("ApplySell NO failed: %v", err)
	}
	userNo -= sellNoAmt
	collateral -= (payNo + sFeeNo)
	feesAccrued += sFeeNo
	_ = assertInvariants("sell NO", k, true)

	if feesAccrued <= 0 {
		t.Fatalf("expected positive fees accrued, got %d", feesAccrued)
	}
}

func TestRoundTripNeverExtractsValue(t *testing.T) {
	p, _, _, err := NewPool(5_000_000, 5000, 0) // even with 0% fee
	if err != nil {
		t.Fatalf("NewPool failed: %v", err)
	}
	in := int64(1_234_567)
	shares, _, err := p.ApplyBuy(true, in)
	if err != nil {
		t.Fatalf("ApplyBuy failed: %v", err)
	}
	out, _, err := p.ApplySell(true, shares)
	if err != nil {
		t.Fatalf("ApplySell failed: %v", err)
	}
	if out > in {
		t.Fatalf("arbitrage leak! round-trip returned %d > input %d", out, in)
	}
	if in-out > 5 {
		t.Fatalf("excessive rounding loss on 0-fee round-trip: in=%d out=%d", in, out)
	}
}

func TestExtremeAmountsNoOverflow(t *testing.T) {
	// 1,000,000 GNOT = 1e12 ugnot (k = 1e24, exceeds int64 max ~9.2e18)
	p, _, _, err := NewPool(1_000_000_000_000, 5000, 100)
	if err != nil {
		t.Fatalf("NewPool large failed: %v", err)
	}
	shares, fee, err := p.ApplyBuy(true, 10_000)
	if err != nil {
		t.Fatalf("tiny buy on huge pool failed: %v", err)
	}
	if shares <= 0 || fee != 100 {
		t.Fatalf("unexpected tiny buy result: shares=%d fee=%d", shares, fee)
	}
	payout, _, err := p.ApplySell(true, shares)
	if err != nil {
		t.Fatalf("tiny sell on huge pool failed: %v", err)
	}
	if payout <= 0 || payout >= 10_000 {
		t.Fatalf("unexpected payout=%d", payout)
	}
}
