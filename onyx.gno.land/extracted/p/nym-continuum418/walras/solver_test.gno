package walras

import (
	"testing"
)

func TestMulDiv128PrecisionAndOverflow(t *testing.T) {
	// Large product that would overflow int64 if computed as (a * b) / d directly.
	a := int64(5_000_000_000_000) // 5e12
	b := int64(4_000_000_000)     // 4e9 -> a*b = 2e22 > MaxInt64 (~9.22e18)
	d := int64(1_000_000)         // 1e6 -> quotient = 2e16

	down, ok := MulDivDown(a, b, d)
	if !ok || down != 20_000_000_000_000_000 {
		t.Fatalf("MulDivDown large failed: got (%d, %v)", down, ok)
	}

	// Rounding direction check: 10 * 3 / 4 = 7.5 -> down=7, up=8.
	qDown, ok1 := MulDivDown(10, 3, 4)
	qUp, ok2 := MulDivUp(10, 3, 4)
	if !ok1 || !ok2 || qDown != 7 || qUp != 8 {
		t.Fatalf("rounding mismatch: down=%d up=%d", qDown, qUp)
	}

	// Exact division: 12 * 3 / 4 = 9 -> both 9.
	eDown, _ := MulDivDown(12, 3, 4)
	eUp, _ := MulDivUp(12, 3, 4)
	if eDown != 9 || eUp != 9 {
		t.Fatalf("exact div mismatch: down=%d up=%d", eDown, eUp)
	}

	// Invalid inputs must fail closed.
	if _, ok := MulDivDown(-1, 5, 2); ok {
		t.Fatalf("negative input should fail")
	}
	if _, ok := MulDivUp(5, 5, 0); ok {
		t.Fatalf("zero divisor should fail")
	}
	if _, ok := MulDivDown(maxInt64, maxInt64, 1); ok {
		t.Fatalf("quotient overflow should fail")
	}
}

func TestExactWalrasianEquilibriumLinearCurves(t *testing.T) {
	// Buyer demand: D_b(p) = max(0, (3_000_000 - p) / 1000) -> 0 at p=3.0, 1000 at p=2.0
	// Seller supply: D_s(p) = -max(0, (p - 1_000_000) / 1000) -> 0 at p=1.0, -1000 at p=2.0
	// Exact equilibrium: p* = 2_000_000 (2.0), matched = 1000 base!
	participants := []Participant{
		{
			ID:          "buyer",
			MaxBuy:      10_000,
			QuoteBudget: 5_000_000,
			Demand: func(p int64) int64 {
				if p >= 3_000_000 {
					return 0
				}
				return (3_000_000 - p) / 1000
			},
		},
		{
			ID:      "seller",
			MaxSell: 10_000,
			Demand: func(p int64) int64 {
				if p <= 1_000_000 {
					return 0
				}
				return -(p - 1_000_000) / 1000
			},
		},
	}

	res, err := Solve(participants, 500_000, 5_000_000, 30) // 30 bps = 0.30%
	if err != nil {
		t.Fatalf("Solve failed: %v", err)
	}
	if res.ClearingPrice != 2_000_000 {
		t.Fatalf("expected p*=2000000, got %d", res.ClearingPrice)
	}
	if res.MatchedBase != 1000 {
		t.Fatalf("expected matched=1000, got %d", res.MatchedBase)
	}
	assertConservation(t, res, participants)
}

func TestCoWZeroSandwichUniformPrice(t *testing.T) {
	// Two opposite limit traders cross directly (Coincidence of Wants):
	// Alice willing to buy 500 base up to p=2.50 (2_500_000)
	// Bob willing to sell 500 base down to p=1.50 (1_500_000)
	// Plus an LP curve centered at 2.00 -> uniform p* clears near 2.00 so BOTH Alice and Bob get massive price improvement!
	participants := []Participant{
		{
			ID:          "alice-cow-buy",
			MaxBuy:      500,
			QuoteBudget: 1500, // enough for 500 * 2.50 = 1250
			Demand: func(p int64) int64 {
				if p <= 2_500_000 {
					return 500
				}
				return 0
			},
		},
		{
			ID:      "bob-cow-sell",
			MaxSell: 500,
			Demand: func(p int64) int64 {
				if p >= 1_500_000 {
					return -500
				}
				return 0
			},
		},
		{
			ID:          "lp-anchor",
			MaxBuy:      1000,
			MaxSell:     1000,
			QuoteBudget: 5000,
			Demand: func(p int64) int64 {
				// Anchor curve crossing 0 at p=2_000_000
				return (2_000_000 - p) / 1000
			},
		},
	}

	res, err := Solve(participants, 1_000_000, 3_000_000, 10)
	if err != nil {
		t.Fatalf("Solve error: %v", err)
	}
	if res.ClearingPrice != 2_000_000 {
		t.Fatalf("expected uniform CoW p*=2000000, got %d", res.ClearingPrice)
	}
	if res.Fills[0].BaseDelta != 500 || res.Fills[1].BaseDelta != -500 {
		t.Fatalf("expected Alice +500 and Bob -500, got %+v", res.Fills)
	}
	// LP anchor did not even need to lose inventory because Alice & Bob matched peer-to-peer!
	if res.Fills[2].BaseDelta != 0 {
		t.Fatalf("expected LP neutral (0), got %d", res.Fills[2].BaseDelta)
	}
	assertConservation(t, res, participants)
}

func TestProRataRationingZeroDust(t *testing.T) {
	// 3 buyers each want 100 base at p <= 2.00 (total 300), only 100 base for sale -> pro-rata 34, 33, 33 = 100 exact!
	participants := []Participant{
		{ID: "b1", MaxBuy: 100, QuoteBudget: 300, Demand: func(p int64) int64 { return 100 }},
		{ID: "b2", MaxBuy: 100, QuoteBudget: 300, Demand: func(p int64) int64 { return 100 }},
		{ID: "b3", MaxBuy: 100, QuoteBudget: 300, Demand: func(p int64) int64 { return 100 }},
		{ID: "s1", MaxSell: 100, Demand: func(p int64) int64 { return -100 }},
	}

	res, err := Solve(participants, 1_000_000, 2_000_000, 0)
	if err != nil {
		t.Fatalf("Solve failed: %v", err)
	}
	if res.MatchedBase != 100 {
		t.Fatalf("expected matched=100, got %d", res.MatchedBase)
	}
	sumBuy := res.Fills[0].BaseDelta + res.Fills[1].BaseDelta + res.Fills[2].BaseDelta
	if sumBuy != 100 {
		t.Fatalf("pro-rata dust leak: sumBuy=%d", sumBuy)
	}
	assertConservation(t, res, participants)
}

func TestQuoteBudgetHardCap(t *testing.T) {
	// Buyer demands 1000 base but only escrowed 75 quote; at p=1.50 (1_500_000), max affordable is 50 base.
	participants := []Participant{
		{ID: "poor-buyer", MaxBuy: 1000, QuoteBudget: 75, Demand: func(p int64) int64 { return 1000 }},
		{ID: "seller", MaxSell: 1000, Demand: func(p int64) int64 {
			if p >= 1_500_000 {
				return -1000
			}
			return 0
		}},
	}

	res, err := Solve(participants, 1_000_000, 3_000_000, 20)
	if err != nil {
		t.Fatalf("Solve failed: %v", err)
	}
	if -res.Fills[0].QuoteDelta > 75 {
		t.Fatalf("buyer spent %d > budget 75", -res.Fills[0].QuoteDelta)
	}
	assertConservation(t, res, participants)
}

func TestUncrossedBookReturnsZeroMatch(t *testing.T) {
	participants := []Participant{
		{ID: "low-bid", MaxBuy: 100, QuoteBudget: 100, Demand: func(p int64) int64 {
			if p <= 900_000 {
				return 100
			}
			return 0
		}},
		{ID: "high-ask", MaxSell: 100, Demand: func(p int64) int64 {
			if p >= 1_500_000 {
				return -100
			}
			return 0
		}},
	}
	res, err := Solve(participants, 500_000, 2_000_000, 10)
	if err != nil {
		t.Fatalf("Solve failed: %v", err)
	}
	if res.MatchedBase != 0 {
		t.Fatalf("expected 0 match on uncrossed book, got %d", res.MatchedBase)
	}
	assertConservation(t, res, participants)
}

func TestAdversarialMinInt64DemandClamping(t *testing.T) {
	// Two's-complement trap: -minInt64 overflows back to minInt64 (< 0) in naive code,
	// bypassing MaxSell=250 and corrupting totalSell. Verify safeNegAbs clamps cleanly!
	seller := Participant{
		ID:      "minint64-seller",
		MaxSell: 250,
		Demand:  func(_ int64) int64 { return minInt64 },
	}
	if got := EffectiveDemand(seller, PriceScale); got != -250 {
		t.Fatalf("expected EffectiveDemand to clamp minInt64 to -250, got %d", got)
	}
	if abs64(minInt64) != maxInt64 {
		t.Fatalf("expected abs64(minInt64) == maxInt64, got %d", abs64(minInt64))
	}

	buyer := Participant{
		ID:          "normal-buyer",
		MaxBuy:      400,
		QuoteBudget: 1_000,
		Demand:      func(_ int64) int64 { return 400 },
	}
	res, err := Solve([]Participant{buyer, seller}, 1_000_000, 2_000_000, 10)
	if err != nil {
		t.Fatalf("Solve failed on minInt64 demand: %v", err)
	}
	if res.MatchedBase != 250 || res.Fills[1].BaseDelta != -250 {
		t.Fatalf("expected matched=250 and seller=-250, got matched=%d fill=%+v", res.MatchedBase, res.Fills[1])
	}
	assertConservation(t, res, []Participant{buyer, seller})
}

func TestAdversarialMaxInt64AggregateSaturation(t *testing.T) {
	// Multiple participants returning MaxInt64 / MinInt64 must saturate totalBuy / totalSell
	// at maxInt64 without wrapping negative or violating pro-rata conservation.
	participants := []Participant{
		{
			ID:          "whale-b1",
			MaxBuy:      maxInt64,
			QuoteBudget: maxInt64,
			Demand:      func(_ int64) int64 { return maxInt64 },
		},
		{
			ID:          "whale-b2",
			MaxBuy:      maxInt64,
			QuoteBudget: maxInt64,
			Demand:      func(_ int64) int64 { return maxInt64 },
		},
		{
			ID:      "small-seller",
			MaxSell: 1_000,
			Demand:  func(_ int64) int64 { return minInt64 },
		},
	}

	// At p=1 (0.000001 quote/base), each whale buyer can afford maxInt64 base,
	// so raw sum of buys is 2 * maxInt64 -> saturates cleanly at maxInt64.
	tb, ts, z := EvaluateAggregate(participants, 1)
	if tb != maxInt64 {
		t.Fatalf("expected totalBuy saturated at maxInt64, got %d", tb)
	}
	if ts != 1_000 {
		t.Fatalf("expected totalSell=1000, got %d", ts)
	}
	if z != maxInt64-1_000 {
		t.Fatalf("unexpected excess demand z=%d", z)
	}

	res, err := Solve(participants, 1, 1_000_000, 20)
	if err != nil {
		t.Fatalf("Solve failed under MaxInt64 saturation: %v", err)
	}
	if res.MatchedBase != 1_000 {
		t.Fatalf("expected matched=1000, got %d", res.MatchedBase)
	}
	if res.Fills[0].BaseDelta != 500 || res.Fills[1].BaseDelta != 500 {
		t.Fatalf("expected fair 500/500 pro-rata split under saturated totalBuy, got %+v", res.Fills)
	}
	assertConservation(t, res, participants)
}

func assertConservation(t *testing.T, res Result, participants []Participant) {
	t.Helper()
	var sumBase, sumQuote int64
	for i, f := range res.Fills {
		sumBase += f.BaseDelta
		sumQuote += f.QuoteDelta
		if f.BaseDelta > 0 && -f.QuoteDelta > participants[i].QuoteBudget {
			t.Fatalf("participant %s overspent quote budget: %d > %d", f.ID, -f.QuoteDelta, participants[i].QuoteBudget)
		}
		if f.BaseDelta < 0 && -f.BaseDelta > participants[i].MaxSell {
			t.Fatalf("participant %s oversold base escrow: %d > %d", f.ID, -f.BaseDelta, participants[i].MaxSell)
		}
	}
	if sumBase != 0 {
		t.Fatalf("base conservation violated: sumBase=%d", sumBase)
	}
	// sumQuote = netQuoteOut - grossQuote = -ProtocolFee
	if sumQuote+res.ProtocolFee != 0 {
		t.Fatalf("quote conservation violated: sumQuote=%d protocolFee=%d", sumQuote, res.ProtocolFee)
	}
	if res.ProtocolFee < 0 {
		t.Fatalf("negative protocol revenue: %d", res.ProtocolFee)
	}
}
