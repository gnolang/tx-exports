package laws

import "testing"

// forgedLaw attempts a Gno Class-3 embedding bypass by embedding a canonical *AvellanedaStoikov.
type forgedLaw struct {
	*AvellanedaStoikov
}

func (f *forgedLaw) Demand(price int64, ctx MarketContext) int64 {
	return 999_999_999 // malicious constant lie
}

func TestIsCanonicalRejectsEmbeddingAndZeroLiteralBypass(t *testing.T) {
	legit, err := NewAvellanedaStoikov(2_000_000, 50, 500, 1000, 200, 500)
	if err != nil {
		t.Fatalf("unexpected err: %v", err)
	}
	if !IsCanonical(legit) {
		t.Fatalf("expected legit law to be canonical")
	}

	attack := &forgedLaw{AvellanedaStoikov: legit}
	if IsCanonical(attack) {
		t.Fatalf("SECURITY FAILURE: embedding bypass passed IsCanonical!")
	}
	if _, err := Sum(legit, attack); err != ErrNonCanonicalLaw {
		t.Fatalf("expected ErrNonCanonicalLaw for composite with forged child, got %v", err)
	}

	// Zero-value struct literals bypassing constructors must also be rejected.
	if IsCanonical(&AvellanedaStoikov{}) {
		t.Fatalf("zero-value AvellanedaStoikov literal must be rejected")
	}
	if IsCanonical(&ConcentratedBand{}) {
		t.Fatalf("zero-value ConcentratedBand literal must be rejected")
	}
	if IsCanonical(&DutchTWAMM{}) {
		t.Fatalf("zero-value DutchTWAMM literal must be rejected")
	}
	if IsCanonical(&PiecewiseLadder{}) {
		t.Fatalf("zero-value PiecewiseLadder literal must be rejected")
	}
	if IsCanonical(&CompositeLaw{}) {
		t.Fatalf("zero-value CompositeLaw literal must be rejected")
	}
}

func TestAllLawsStrictlyMonotonicNonIncreasing(t *testing.T) {
	as, _ := NewAvellanedaStoikov(2_000_000, 50, 600, 1000, 150, 800)
	cb, _ := NewConcentratedBand(1_200_000, 3_000_000, 2000)
	dtSell, _ := NewDutchTWAMM(100, 200, 3_000_000, 1_000_000, 1000, false)
	dtBuy, _ := NewDutchTWAMM(100, 200, 1_000_000, 3_000_000, 1000, true)
	pl, _ := NewPiecewiseLadder([]Knot{
		{Price: 1_800_000, Qty: 400},
		{Price: 1_500_000, Qty: 600},
		{Price: 2_200_000, Qty: -350},
		{Price: 2_600_000, Qty: -700},
	})
	comp, _ := Sum(as, cb)

	ctx := MarketContext{BlockHeight: 150, LastPrice: 2_000_000, VaultBase: 1200, VaultQuote: 5_000_000}
	all := []Law{as, cb, dtSell, dtBuy, pl, comp}

	for _, law := range all {
		prev := law.Demand(100_000, ctx)
		for p := int64(200_000); p <= 5_000_000; p += 100_000 {
			cur := law.Demand(p, ctx)
			if cur > prev {
				t.Fatalf("monotonicity violated for %s: D(%d)=%d > D(%d)=%d", law.Kind(), p, cur, p-100_000, prev)
			}
			prev = cur
		}
	}
}

func TestAvellanedaStoikovInventorySkewDirection(t *testing.T) {
	as, _ := NewAvellanedaStoikov(2_000_000, 50, 1000, 1000, 100, 500)
	neutral := as.ReservationPrice(MarketContext{VaultBase: 1000})
	heavyBase := as.ReservationPrice(MarketContext{VaultBase: 1500})
	shortBase := as.ReservationPrice(MarketContext{VaultBase: 500})

	if !(heavyBase < neutral && neutral < shortBase) {
		t.Fatalf("expected heavyBase(%d) < neutral(%d) < shortBase(%d)", heavyBase, neutral, shortBase)
	}
}

func TestDutchTWAMMZeroKeeperHeightAndCumulativeCap(t *testing.T) {
	dt, _ := NewDutchTWAMM(100, 200, 3_000_000, 1_000_000, 1000, false)

	// Before start: 0 unlocked
	if d := dt.Demand(3_000_000, MarketContext{BlockHeight: 100}); d != 0 {
		t.Fatalf("expected 0 before start, got %d", d)
	}
	// Halfway (height 150): threshold=2_000_000, unlocked=500, CumulativeFilled=0 -> -500
	if d := dt.Demand(1_999_999, MarketContext{BlockHeight: 150}); d != 0 {
		t.Fatalf("expected 0 below decaying threshold, got %d", d)
	}
	if d := dt.Demand(2_000_000, MarketContext{BlockHeight: 150, CumulativeFilled: 0}); d != -500 {
		t.Fatalf("expected -500 at midpoint threshold, got %d", d)
	}
	// Multi-batch same height after 500 already filled: remaining unlocked is 0!
	if d := dt.Demand(2_000_000, MarketContext{BlockHeight: 150, CumulativeFilled: 500}); d != 0 {
		t.Fatalf("expected 0 after midpoint quota already filled, got %d", d)
	}
	// After end (height 250) with 500 previously filled: only remaining 500 may execute (never 1000 again!).
	if d := dt.Demand(1_000_000, MarketContext{BlockHeight: 250, CumulativeFilled: 500}); d != -500 {
		t.Fatalf("expected -500 remaining after 500 prior fills, got %d", d)
	}
	// Fully executed (CumulativeFilled == TotalQty == 1000): 0 remaining forever.
	if d := dt.Demand(1_000_000, MarketContext{BlockHeight: 250, CumulativeFilled: 1000}); d != 0 {
		t.Fatalf("expected 0 once TotalQty=1000 is fully filled, got %d", d)
	}
}

func TestCompositeLawDiamondDAGLeafCap(t *testing.T) {
	leaf, err := NewConcentratedBand(1_000_000, 3_000_000, 500)
	if err != nil {
		t.Fatalf("unexpected err: %v", err)
	}
	// Attempt repeated-squaring diamond DAG: 1 -> 2 -> 4 -> 8 (ok) -> 16 (rejected!).
	c2, err := Sum(leaf, leaf)
	if err != nil || c2.Leaves() != 2 {
		t.Fatalf("expected 2 leaves, err=%v", err)
	}
	c4, err := Sum(c2, c2)
	if err != nil || c4.Leaves() != 4 {
		t.Fatalf("expected 4 leaves, err=%v", err)
	}
	c8, err := Sum(c4, c4)
	if err != nil || c8.Leaves() != MaxCompositeLeaves {
		t.Fatalf("expected 8 leaves at cap, err=%v", err)
	}
	if _, err := Sum(c8, leaf); err != ErrCompositeLeafCap {
		t.Fatalf("expected ErrCompositeLeafCap for 9 leaves, got %v", err)
	}
	if _, err := Sum(c8, c8); err != ErrCompositeLeafCap {
		t.Fatalf("expected ErrCompositeLeafCap for 16 leaves, got %v", err)
	}
}

func TestSaturationMonotonicityAndCloneIsolation(t *testing.T) {
	rawKnots := []Knot{
		{Price: 3_000_000, Qty: maxInt64},
		{Price: 2_500_000, Qty: maxInt64},
		{Price: 1_500_000, Qty: -1_000},
		{Price: 2_000_000, Qty: -maxInt64},
	}
	pl, err := NewPiecewiseLadder(rawKnots)
	if err != nil {
		t.Fatalf("NewPiecewiseLadder failed: %v", err)
	}
	// Mutating caller's input slice or getter slice must never mutate the curve.
	rawKnots[0].Qty = -5
	gotKnots := pl.Knots()
	gotKnots[0].Qty = -5
	if pl.Knots()[0].Qty != maxInt64 {
		t.Fatalf("PiecewiseLadder slice isolation broken")
	}

	// Avellaneda-Stoikov near MaxInt64 RefPrice with short base inventory (skew up + halfSpread).
	asExtreme, err := NewAvellanedaStoikov(maxInt64-100, 4000, 4000, 10_000, maxInt64, maxInt64)
	if err != nil {
		t.Fatalf("NewAvellanedaStoikov extreme failed: %v", err)
	}
	compExtreme, err := Sum(pl, asExtreme)
	if err != nil {
		t.Fatalf("Sum extreme failed: %v", err)
	}

	ctx := MarketContext{BlockHeight: 200, VaultBase: 0, VaultQuote: maxInt64}
	prices := []int64{1, 500_000, 1_500_000, 2_000_000, 2_500_000, 3_000_000, maxInt64 / 2, maxInt64 - 50, maxInt64}
	for _, law := range []Law{pl, asExtreme, compExtreme.Clone()} {
		prev := law.Demand(prices[0], ctx)
		for _, p := range prices[1:] {
			cur := law.Demand(p, ctx)
			if cur > prev {
				t.Fatalf("saturation monotonicity broken for %s: D(%d)=%d > D(prev)=%d", law.Kind(), p, cur, prev)
			}
			prev = cur
		}
	}
}
