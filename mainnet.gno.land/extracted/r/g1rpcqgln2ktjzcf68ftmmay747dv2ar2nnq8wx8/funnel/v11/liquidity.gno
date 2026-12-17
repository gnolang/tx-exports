package funnel

import (
	zapmath "gno.land/p/g1rpcqgln2ktjzcf68ftmmay747dv2ar2nnq8wx8/zapmath/v3"
	gnsmath "gno.land/p/gnoswap/gnsmath/v1"
	u256 "gno.land/p/gnoswap/uint256/v1"
	"gno.land/r/gnoswap/pool"
	"gno.land/r/gnoswap/position"
)

func poolPriceNow(path string) *u256.Uint {
	price, err := pool.GetSlot0SqrtPriceX96(path)
	checkErr(err)
	return u256.MustFromDecimal(price)
}

// Compute minima from the expected pool consumption at the post-swap price.
// One-sided bands intentionally have a zero minimum on the unused side.
func mintLimits(price *u256.Uint, lo, hi int32, x, y, slip int64) (int64, int64) {
	if x < 0 || y < 0 || slip < 0 || slip > MaxSlippageBps || lo >= hi {
		panic("funnel: invalid mint budget")
	}
	a, b := gnsmath.TickMathGetSqrtRatioAtTick(lo), gnsmath.TickMathGetSqrtRatioAtTick(hi)
	l := gnsmath.GetLiquidityForAmounts(price, a, b, u256.NewUint(uint64(x)), u256.NewUint(uint64(y)))
	if l.IsZero() {
		return 0, 0
	}
	expect0, expect1 := gnsmath.GetAmountsForLiquidity(price, a, b, l)
	return mintFloor(toInt64(expect0), slip), mintFloor(toInt64(expect1), slip)
}

func mintFloor(amount, slip int64) int64 {
	min := zapmath.ApplySlippage(amount, uint64(slip))
	if amount > 0 && min == 0 {
		return 1
	}
	return min
}

func checkFill(liquidity, used0, used1 string, min0, min1, x, y int64) {
	dx, dy := mustParseInt(used0), mustParseInt(used1)
	if u256.MustFromDecimal(liquidity).IsZero() || dx < min0 || dy < min1 || dx > x || dy > y || (dx == 0 && dy == 0) {
		panic("funnel: mint outside limits")
	}
}

func mintRange(cur realm, caller address, token0, token1 string, fee uint32, lo, hi int32,
	x, y int64, price *u256.Uint, deadline, slip int64) (uint64, string, string, string) {
	min0, min1 := mintLimits(price, lo, hi, x, y, slip)
	if min0 == 0 && min1 == 0 {
		panic("funnel: range too small for mint")
	}
	id, liquidity, used0, used1 := position.Mint(cross(cur), token0, token1, fee, lo, hi,
		i64(x), i64(y), i64(min0), i64(min1), deadline, caller, "")
	checkFill(liquidity, used0, used1, min0, min1, x, y)
	return id, liquidity, used0, used1
}
