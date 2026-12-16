package zapmath

import (
	"testing"

	gnsmath "gno.land/p/gnoswap/gnsmath/v1"
	u256 "gno.land/p/gnoswap/uint256/v1"
)

func sqrtAt(t int32) *u256.Uint { return gnsmath.TickMathGetSqrtRatioAtTick(t) }

func TestTickDeltaForRatio(t *testing.T) {
	cases := []struct {
		num, den uint64
		want     int32
	}{
		{1, 1, 0},
		{10001, 10000, 1}, // exactly one tick
		{10002, 10000, 2}, // 1.0001^2 = 1.00020001 >= 1.0002
		{2, 1, 6932},      // ln2/ln1.0001 = 6931.8
		{11, 10, 954},     // ln1.1/ln1.0001 = 953.1
	}
	for _, c := range cases {
		got := TickDeltaForRatio(c.num, c.den)
		if got != c.want {
			t.Errorf("TickDeltaForRatio(%d,%d) = %d, want %d", c.num, c.den, got, c.want)
		}
		// minimality: one tick less must fall short of the ratio
		if got > 0 {
			below := priceX96AtTick(got - 1)
			target := u256.MulDivRoundingUp(u256.NewUint(c.num), q96, u256.NewUint(c.den))
			if below.Gte(target) {
				t.Errorf("TickDeltaForRatio(%d,%d) = %d is not minimal", c.num, c.den, got)
			}
		}
	}
}

func TestTickDeltaForRatioRejectsBelowOne(t *testing.T) {
	defer func() {
		if recover() == nil {
			t.Fatal("expected panic for ratio below one")
		}
	}()
	TickDeltaForRatio(9, 10)
}

func TestSpacingRounding(t *testing.T) {
	cases := []struct{ tick, sp, floor, ceil int32 }{
		{0, 60, 0, 0},
		{59, 60, 0, 60},
		{60, 60, 60, 60},
		{-1, 60, -60, 0},
		{-60, 60, -60, -60},
		{-61, 60, -120, -60},
		{13656, 60, 13620, 13680},
	}
	for _, c := range cases {
		if got := floorToSpacing(c.tick, c.sp); got != c.floor {
			t.Errorf("floor(%d,%d)=%d want %d", c.tick, c.sp, got, c.floor)
		}
		if got := ceilToSpacing(c.tick, c.sp); got != c.ceil {
			t.Errorf("ceil(%d,%d)=%d want %d", c.tick, c.sp, got, c.ceil)
		}
	}
}

func TestFullRange(t *testing.T) {
	lo, hi := FullRange(60)
	if lo != -887220 || hi != 887220 {
		t.Fatalf("FullRange(60) = %d,%d", lo, hi)
	}
	lo, hi = FullRange(200)
	if lo != -887200 || hi != 887200 {
		t.Fatalf("FullRange(200) = %d,%d", lo, hi)
	}
	lo, hi = RangeTicks(13656, 60, 0)
	if lo != -887220 || hi != 887220 {
		t.Fatalf("RangeTicks(...,0) should be full range, got %d,%d", lo, hi)
	}
}

func TestRangeTicksTenPercent(t *testing.T) {
	// +10% = 954 ticks, -10% = ln(1/0.9)/ln(1.0001) = 1053.7 -> 1054 ticks
	lo, hi := RangeTicks(13656, 60, 1000)
	if lo != floorToSpacing(13656-1054, 60) || hi != ceilToSpacing(13656+954, 60) {
		t.Fatalf("RangeTicks(13656,60,1000) = %d,%d", lo, hi)
	}
	if lo != 12600 || hi != 14640 {
		t.Fatalf("unexpected aligned ticks %d,%d", lo, hi)
	}
	if lo%60 != 0 || hi%60 != 0 || !(lo < 13656 && 13656 < hi) {
		t.Fatal("range must be aligned and contain the current tick")
	}
}

func TestRangeTicksNegativeAndEdges(t *testing.T) {
	lo, hi := RangeTicks(-13656, 10, 500)
	if lo%10 != 0 || hi%10 != 0 || !(lo < -13656 && -13656 < hi) {
		t.Fatalf("negative tick range wrong: %d,%d", lo, hi)
	}
	// near the top bound the range is clipped but stays valid
	lo, hi = RangeTicks(887000, 200, 5000)
	if hi != 887200 || lo >= hi {
		t.Fatalf("edge range wrong: %d,%d", lo, hi)
	}
}

func TestRangeTicksRejectsHugeBand(t *testing.T) {
	defer func() {
		if recover() == nil {
			t.Fatal("expected panic for range >= 99%")
		}
	}()
	RangeTicks(0, 60, 9901)
}

func TestSwapAmountOutOfRange(t *testing.T) {
	// price below the range: the position is all token0
	sp := sqrtAt(-1000)
	a, b := sqrtAt(0), sqrtAt(600)
	if s := SwapAmount(sp, a, b, 1_000_000, true, 3000); s != 0 {
		t.Errorf("token0 in, range needs only token0: swap %d, want 0", s)
	}
	if s := SwapAmount(sp, a, b, 1_000_000, false, 3000); s != 1_000_000 {
		t.Errorf("token1 in, range needs only token0: swap %d, want all", s)
	}
	// price above the range: the position is all token1
	sp = sqrtAt(1000)
	if s := SwapAmount(sp, a, b, 1_000_000, true, 3000); s != 1_000_000 {
		t.Errorf("token0 in, range needs only token1: swap %d, want all", s)
	}
	if s := SwapAmount(sp, a, b, 1_000_000, false, 3000); s != 0 {
		t.Errorf("token1 in, range needs only token1: swap %d, want 0", s)
	}
}

func TestSwapAmountSymmetricRangeAtParity(t *testing.T) {
	// At price 1 with a symmetric tick range, both sides hold equal value,
	// so without fees exactly half is swapped.
	sp := sqrtAt(0)
	a, b := sqrtAt(-600), sqrtAt(600)
	s := SwapAmount(sp, a, b, 1_000_000, true, 0)
	if s < 499_990 || s > 500_010 {
		t.Fatalf("no-fee parity swap = %d, want ~500000", s)
	}
	// with a fee the received side shrinks, so slightly more is swapped
	sf := SwapAmount(sp, a, b, 1_000_000, true, 3000)
	if sf <= s {
		t.Fatalf("fee should increase the swap: %d <= %d", sf, s)
	}
}

// After swapping the computed amount at a price, the remainder and the output
// should be in the range's ratio: providing both should leave almost nothing.
func TestSwapAmountLeavesLittleDust(t *testing.T) {
	tick := int32(13656)
	sp := sqrtAt(tick)
	lo, hi := RangeTicks(tick, 60, 1000)
	a, b := sqrtAt(lo), sqrtAt(hi)

	for _, zeroForOne := range []bool{true, false} {
		in := int64(10_000_000_000)
		fee := uint64(3000)
		s := SwapAmount(sp, a, b, in, zeroForOne, fee)
		out := QuoteOut(sp, s, zeroForOne, fee)
		var amt0, amt1 int64
		if zeroForOne {
			amt0, amt1 = in-s, out
		} else {
			amt0, amt1 = out, in-s
		}
		liq := gnsmath.GetLiquidityForAmounts(sp, a, b, u256.NewUint(uint64(amt0)), u256.NewUint(uint64(amt1)))
		used0, used1 := gnsmath.GetAmountsForLiquidity(sp, a, b, liq)
		left0 := amt0 - int64(used0.Uint64())
		left1 := amt1 - int64(used1.Uint64())
		// leftovers within 0.01% of each side
		if left0*10000 > amt0+10000 || left1*10000 > amt1+10000 {
			t.Errorf("zeroForOne=%v: too much dust left0=%d/%d left1=%d/%d", zeroForOne, left0, amt0, left1, amt1)
		}
	}
}

func TestQuoteOutAtParity(t *testing.T) {
	sp := sqrtAt(0)
	if got := QuoteOut(sp, 1_000_000, true, 0); got < 999_999 || got > 1_000_000 {
		t.Fatalf("QuoteOut parity = %d", got)
	}
	if got := QuoteOut(sp, 1_000_000, false, 3000); got < 996_999 || got > 997_000 {
		t.Fatalf("QuoteOut parity with 0.3%% fee = %d", got)
	}
	// price 2 (tick 6932): 1 token0 -> ~2 token1
	sp = sqrtAt(6932)
	got := QuoteOut(sp, 1_000_000, true, 0)
	if got < 2_000_000 || got > 2_000_200 {
		t.Fatalf("QuoteOut at price 2 = %d", got)
	}
}

func TestApplySlippage(t *testing.T) {
	if ApplySlippage(1_000_000, 50) != 995_000 {
		t.Fatal("0.5% slippage")
	}
	if ApplySlippage(0, 50) != 0 || ApplySlippage(7, 0) != 7 {
		t.Fatal("edge slippage")
	}
}

func TestAbsDiff(t *testing.T) {
	if AbsDiff(-5, 5) != 10 || AbsDiff(5, -5) != 10 || AbsDiff(3, 3) != 0 {
		t.Fatal("AbsDiff")
	}
}

// referenceDelta is the plain full-range binary search the bracketed version
// must agree with.
func referenceDelta(num, den uint64) int32 {
	target := u256.MulDivRoundingUp(u256.NewUint(num), q96, u256.NewUint(den))
	lo, hi := int32(0), MaxTick
	if priceX96AtTick(hi).Lt(target) {
		return MaxTick
	}
	for lo < hi {
		mid := lo + (hi-lo)/2
		if priceX96AtTick(mid).Gte(target) {
			hi = mid
		} else {
			lo = mid + 1
		}
	}
	return lo
}

func TestTickDeltaMatchesReference(t *testing.T) {
	cases := [][2]uint64{
		{10001, 10000}, {10050, 10000}, {10500, 10000}, {11000, 10000}, {15000, 10000},
		{20000, 10000}, {10000, 9000}, {10000, 5000}, {10000, 100}, {10000, 1},
		{3, 2}, {1000003, 1000000}, {7, 7},
	}
	for _, c := range cases {
		got, want := TickDeltaForRatio(c[0], c[1]), referenceDelta(c[0], c[1])
		if got != want {
			t.Errorf("TickDeltaForRatio(%d,%d) = %d, reference %d", c[0], c[1], got, want)
		}
	}
}

func TestSwapAmountPairMatchesSingleSided(t *testing.T) {
	tick := int32(13656)
	sp := sqrtAt(tick)
	lo, hi := RangeTicks(tick, 60, 1000)
	a, b := sqrtAt(lo), sqrtAt(hi)
	for _, fee := range []uint64{0, 3000, 4500} {
		single0 := SwapAmount(sp, a, b, 10_000_000, true, fee)
		s0, z0 := SwapAmountPair(sp, a, b, 10_000_000, 0, fee)
		if !z0 || AbsDiff(int32(s0), int32(single0)) > 2 {
			t.Errorf("fee %d token0: pair=%d,%v single=%d", fee, s0, z0, single0)
		}
		single1 := SwapAmount(sp, a, b, 10_000_000, false, fee)
		s1, z1 := SwapAmountPair(sp, a, b, 0, 10_000_000, fee)
		if z1 || AbsDiff(int32(s1), int32(single1)) > 2 {
			t.Errorf("fee %d token1: pair=%d,%v single=%d", fee, s1, z1, single1)
		}
	}
}

func TestSwapAmountPairBalancedAndOutOfRange(t *testing.T) {
	sp := sqrtAt(0)
	a, b := sqrtAt(-600), sqrtAt(600)
	// price 1, symmetric range: equal amounts need no swap
	if s, _ := SwapAmountPair(sp, a, b, 1_000_000, 1_000_000, 3000); s > 1 {
		t.Errorf("balanced input swapped %d", s)
	}
	if s, z := SwapAmountPair(sp, a, b, 0, 0, 3000); s != 0 || z {
		t.Errorf("empty input: %d %v", s, z)
	}
	// range entirely above the price needs only token0: sell all token1
	hiA, hiB := sqrtAt(600), sqrtAt(1200)
	if s, z := SwapAmountPair(sp, hiA, hiB, 5_000, 7_000, 3000); z || s != 7_000 {
		t.Errorf("range above price: %d %v, want all 7000 token1", s, z)
	}
	// range entirely below the price needs only token1: sell all token0
	loA, loB := sqrtAt(-1200), sqrtAt(-600)
	if s, z := SwapAmountPair(sp, loA, loB, 5_000, 7_000, 3000); !z || s != 5_000 {
		t.Errorf("range below price: %d %v, want all 5000 token0", s, z)
	}
}

// Moving a lopsided holding into a new range should leave almost nothing.
func TestSwapAmountPairLeavesLittleDust(t *testing.T) {
	tick := int32(13656)
	sp := sqrtAt(tick)
	lo, hi := RangeTicks(tick, 60, 500)
	a, b := sqrtAt(lo), sqrtAt(hi)
	fee := uint64(4500)
	cases := [][2]int64{{9_000_000, 1_000_000}, {100_000, 40_000_000}, {3_000_000, 11_000_000}}
	for _, c := range cases {
		amt0, amt1 := c[0], c[1]
		s, zeroForOne := SwapAmountPair(sp, a, b, amt0, amt1, fee)
		out := QuoteOut(sp, s, zeroForOne, fee)
		if zeroForOne {
			amt0, amt1 = amt0-s, amt1+out
		} else {
			amt0, amt1 = amt0+out, amt1-s
		}
		liq := gnsmath.GetLiquidityForAmounts(sp, a, b, u256.NewUint(uint64(amt0)), u256.NewUint(uint64(amt1)))
		used0, used1 := gnsmath.GetAmountsForLiquidity(sp, a, b, liq)
		left0 := amt0 - int64(used0.Uint64())
		left1 := amt1 - int64(used1.Uint64())
		if left0*10000 > amt0+10000 || left1*10000 > amt1+10000 {
			t.Errorf("%v: too much dust left0=%d/%d left1=%d/%d", c, left0, amt0, left1, amt1)
		}
	}
}
