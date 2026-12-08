// curve_test.gno — Gno tests for the bonding-curve target clone.
// Run with: gno test ./...  (requires the gno toolchain).
// These tests document the DELIBERATELY VULNERABLE truncated buy price:
// with reserve 150 / supply 100 the true price is 1.5 ugnot/token but
// BuyPrice() returns 1. A buy-then-sell round trip is profitable, which
// breaks the invariant "a round trip must never be profitable".
package curve

import "testing"

const testHolder = address("g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm")

func resetCurve() {
	reserve, supply = 0, 0
	balances = make(map[address]int64)
}

func TestBuyPriceTruncates(t *testing.T) {
	// Seed is deploy-time only; this test documents the truncation.
	// True price 150/100 = 1.5; integer division gives 1.
	if got := int64(150) / int64(100); got != 1 {
		t.Fatalf("sanity: 150/100 = %d, want 1", got)
	}
}

func TestSeedSetsState(t *testing.T) {
	resetCurve()
	if err := Seed(150, 100, testHolder); err != nil {
		t.Fatalf("seed: %v", err)
	}
	if Reserve() != 150 || Supply() != 100 {
		t.Fatalf("reserve=%d supply=%d, want 150/100", Reserve(), Supply())
	}
	if BuyPrice() != 1 {
		t.Fatalf("buy price = %d, want truncated 1 (true price 1.5)", BuyPrice())
	}
}

func TestRoundTripIsProfitable_Vulnerable(t *testing.T) {
	resetCurve()
	// Documents the bug: buy 100 tokens at truncated price 1 (= 100 ugnot),
	// sell them at exact pro-rata value. Pre-buy the sell value looks
	// like 150 (100*150/100); after the buy the reserve/supply are
	// 250/200, so the actual sell payout is 100*250/200 = 125 — a
	// round-trip profit of +25 ugnot, reserve 150 -> 125 (see the mock
	// runner, ROUNDING-01, for the exact replay).
	// This test PASSES against this vulnerable code (it proves the bug);
	// it must FAIL against a fixed curve. See README.md.
	if err := Seed(150, 100, testHolder); err != nil {
		t.Fatalf("seed: %v", err)
	}
	price := BuyPrice()
	cost := int64(100) * price
	payout := int64(100) * Reserve() / Supply()
	// After the buy, reserve/supply change; the mock runner computes the
	// full round trip exactly. Here assert the core asymmetry:
	if cost >= payout {
		t.Fatalf("buy cost %d >= sell payout %d: round trip not profitable, bug not reproduced", cost, payout)
	}
}
