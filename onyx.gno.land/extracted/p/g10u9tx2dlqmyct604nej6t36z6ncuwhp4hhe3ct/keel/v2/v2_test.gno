package keel

import "testing"

func TestVolatilityAdaptivePolicy(t *testing.T) {
	pol := VolatilityAdaptivePolicy{}
	if pol.Name() != "volatility-adaptive" {
		t.Fatalf("unexpected policy name: %s", pol.Name())
	}

	// Calm market: dev=0 -> uses MinHalfWidthTicks (300) => 600-tick span [13500, 14100]
	loCalm, hiCalm, mv := pol.ComputeRange(13800, 13800, 60, 0, 0)
	if !mv || hiCalm-loCalm != 600 {
		t.Fatalf("calm band mismatch: [%d,%d] mv=%t", loCalm, hiCalm, mv)
	}

	// Volatile market: dev=100, mult=6 -> 300+600=900 -> 1800-tick span
	loVol, hiVol, mv := pol.ComputeRange(13800, 13700, 60, 0, 0)
	if !mv || hiVol-loVol != 1800 {
		t.Fatalf("volatile band mismatch: [%d,%d] mv=%t", loVol, hiVol, mv)
	}

	// Extreme deviation clamps to MaxHalfWidthTicks (1200 -> 2400 span)
	loClamp, hiClamp, _ := pol.ComputeRange(13800, 13000, 60, 0, 0)
	if hiClamp-loClamp != 2400 {
		t.Fatalf("clamped band mismatch: [%d,%d]", loClamp, hiClamp)
	}

	// Hysteresis holds when spot stays inside 60% of band
	_, _, hold := pol.ComputeRange(13860, 13860, 60, 13500, 14100)
	if hold {
		t.Fatalf("expected hysteresis hold inside band")
	}
}

func TestRangeOrderValidationAndFees(t *testing.T) {
	// ZeroForOne above spot accepted; straddling spot rejected
	if err := ValidateRangeOrder(13821, 13920, 14040, 60, true, 50000); err != nil {
		t.Fatalf("expected valid above-spot order, got %v", err)
	}
	if err := ValidateRangeOrder(13821, 13800, 14040, 60, true, 50000); err == nil {
		t.Fatalf("expected error for straddling zeroForOne order")
	}

	// !ZeroForOne below spot accepted; above spot rejected
	if err := ValidateRangeOrder(13821, 13560, 13740, 60, false, 100000); err != nil {
		t.Fatalf("expected valid below-spot order, got %v", err)
	}
	if err := ValidateRangeOrder(13821, 13740, 13920, 60, false, 100000); err == nil {
		t.Fatalf("expected error for !zeroForOne above spot")
	}

	// Zero amount or unaligned tick rejected
	if err := ValidateRangeOrder(13821, 13921, 14040, 60, true, 50000); err == nil {
		t.Fatalf("expected spacing error")
	}
	if err := ValidateRangeOrder(13821, 13920, 14040, 60, true, 0); err == nil {
		t.Fatalf("expected zero-amount error")
	}

	// Fillable threshold checks
	ask := &RangeOrder{
		ID: 1, Owner: "g1owner", ZeroForOne: true, PositionID: 40,
		Lower: 13920, Upper: 14040, AmountIn: 50000, Liquidity: U256FromUint64(999),
		Status: OrderOpen,
	}
	if IsRangeOrderFillable(ask, 14039) {
		t.Fatalf("ask order should not be fillable below upper tick")
	}
	if !IsRangeOrderFillable(ask, 14040) {
		t.Fatalf("ask order should be fillable at upper tick")
	}

	bid := &RangeOrder{
		ID: 2, Owner: "g1owner", ZeroForOne: false, PositionID: 41,
		Lower: 13560, Upper: 13740, AmountIn: 50000, Liquidity: U256FromUint64(999),
		Status: OrderOpen,
	}
	if IsRangeOrderFillable(bid, 13560) {
		t.Fatalf("bid order should not be fillable at lower tick")
	}
	if !IsRangeOrderFillable(bid, 13559) {
		t.Fatalf("bid order should be fillable strictly below lower tick")
	}

	// Fee split: 7% treasury, 3% keeper, 90% owner (100% principal separate)
	t0, t1, k0, k1, o0, o1 := SplitOrderFee(1000, 200)
	if t0 != 70 || k0 != 30 || o0 != 900 || t1 != 14 || k1 != 6 || o1 != 180 {
		t.Fatalf("unexpected SplitOrderFee result: (%d,%d,%d,%d,%d,%d)", t0, t1, k0, k1, o0, o1)
	}
}
