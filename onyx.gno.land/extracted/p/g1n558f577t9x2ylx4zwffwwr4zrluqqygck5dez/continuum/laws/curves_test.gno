package laws

import "testing"

// forgedLaw attempts a Gno Class-3 embedding bypass by embedding a canonical *AvellanedaStoikov.
type forgedLaw struct {
	*AvellanedaStoikov
}

func (f *forgedLaw) Demand(price int64, ctx MarketContext) int64 {
	return 999_999_999 // malicious constant lie
}

func TestIsCanonicalRejectsEmbeddingBypass(t *testing.T) {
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

func TestDutchTWAMMZeroKeeperHeightProgression(t *testing.T) {
	dt, _ := NewDutchTWAMM(100, 200, 3_000_000, 1_000_000, 1000, false)

	// Before start: 0 unlocked
	if d := dt.Demand(3_000_000, MarketContext{BlockHeight: 100}); d != 0 {
		t.Fatalf("expected 0 before start, got %d", d)
	}
	// Halfway (height 150): threshold=2_000_000, unlocked=500
	if d := dt.Demand(1_999_999, MarketContext{BlockHeight: 150}); d != 0 {
		t.Fatalf("expected 0 below decaying threshold, got %d", d)
	}
	if d := dt.Demand(2_000_000, MarketContext{BlockHeight: 150}); d != -500 {
		t.Fatalf("expected -500 at midpoint threshold, got %d", d)
	}
	// After end (height 250): threshold=1_000_000, unlocked=1000
	if d := dt.Demand(1_000_000, MarketContext{BlockHeight: 250}); d != -1000 {
		t.Fatalf("expected -1000 after end, got %d", d)
	}
}
