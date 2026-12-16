package gena

import (
	"time"

	"gno.land/p/gnoswap/gnsmath/v1"
	u256 "gno.land/p/gnoswap/uint256/v1"

	"gno.land/r/gnoswap/pool"
	"gno.land/r/gnoswap/position"
	"gno.land/r/gnoswap/router"
)

// How a move is scored.
//
// Managed is what the position is worth now: the tokens in the new range, its
// uncollected fees, what was handed back to the owner, and the shadow.
//
// Alone is what it would be worth had nobody touched it: the old liquidity in
// the old range, plus the fees that liquidity would have earned.
//
// Both use one price, averaged over the last minutes of the period, so neither
// side can pick a lucky moment or push the price in one transaction.
//
// The fees are the delicate part. GnoSwap records fees per unit of liquidity,
// and taking the old liquidity out of a range makes each remaining unit earn
// more. Crediting the old position at that inflated rate would let a tiny trade
// in an empty range fake large missed fees. So the rate is scaled back to what
// it would have been with the old liquidity present and the new one absent:
//
//	rate * active / (active - new + old)
//
// where active is the average liquidity while the price was in the range. The
// new liquidity is only active where the two ranges overlap, so the overlap and
// the rest are worked out separately.

// snapshot is a range's running totals. Only differences between two of them
// mean anything, and those differences wrap around.
type snapshot struct {
	fee0, fee1 string // fees per unit of liquidity, X128
	perLiq     string // seconds per unit of active liquidity, X128
	secs       uint32 // seconds the price spent in the range
}

type delta struct {
	fee0, fee1, perLiq *u256.Uint
	secs               uint32
}

func readSnapshot(poolKey string, lower, upper int32) snapshot {
	_, perLiq, secs, err := pool.SnapshotCumulativesInside(poolKey, lower, upper)
	check(err)
	g0, g1, err := pool.GetFeeGrowthGlobalX128(poolKey)
	check(err)
	l0, l1, err := pool.GetTickFeeGrowthOutsideX128(poolKey, lower)
	check(err)
	u0, u1, err := pool.GetTickFeeGrowthOutsideX128(poolKey, upper)
	check(err)
	tick := spotTick(poolKey)
	return snapshot{
		fee0:   growthInside(tick, lower, upper, g0, l0, u0),
		fee1:   growthInside(tick, lower, upper, g1, l1, u1),
		perLiq: perLiq,
		secs:   secs,
	}
}

func growthInside(tick, lower, upper int32, global, outLower, outUpper string) string {
	g := u256.MustFromDecimal(global)
	below := u256.MustFromDecimal(outLower)
	above := u256.MustFromDecimal(outUpper)
	if tick < lower {
		below = sub(g, below)
	}
	if tick >= upper {
		above = sub(g, above)
	}
	return sub(sub(g, below), above).ToString()
}

func since(now, then snapshot) delta {
	d := func(a, b string) *u256.Uint { return sub(u256.MustFromDecimal(a), u256.MustFromDecimal(b)) }
	return delta{d(now.fee0, then.fee0), d(now.fee1, then.fee1), d(now.perLiq, then.perLiq), now.secs - then.secs}
}

func (d delta) minus(o delta) delta {
	return delta{sub(d.fee0, o.fee0), sub(d.fee1, o.fee1), sub(d.perLiq, o.perLiq), d.secs - o.secs}
}

// missed returns the fees old liquidity would have earned over d, had it been
// there in place of the present liquidity.
func (d delta) missed(old, present *u256.Uint) (*u256.Uint, *u256.Uint) {
	liq := old
	if d.secs > 0 && !d.perLiq.IsZero() {
		active := new(u256.Uint).Lsh(u256.NewUint(uint64(d.secs)), 128)
		active = new(u256.Uint).Div(active, d.perLiq)
		if active.Lt(present) {
			active = present
		}
		if active.IsZero() {
			return u256.Zero(), u256.Zero()
		}
		instead := new(u256.Uint).Add(sub(active, present), old)
		liq = u256.MulDiv(old, active, instead)
	} else if present.IsZero() {
		// The price only passed through within a block. There is no telling
		// how much liquidity was there, so it counts for nothing.
		return u256.Zero(), u256.Zero()
	}
	q128 := new(u256.Uint).Lsh(u256.NewUint(1), 128)
	return u256.MulDiv(d.fee0, liq, q128), u256.MulDiv(d.fee1, liq, q128)
}

// overlap returns the part of the old range the new one also covers.
func overlap(m *Move) (int32, int32, bool) {
	lo, up := m.OldLower, m.OldUpper
	if m.NewLower > lo {
		lo = m.NewLower
	}
	if m.NewUpper < up {
		up = m.NewUpper
	}
	return lo, up, lo < up
}

// score values a vault's live move at a price, in quote token base units.
func score(v *Vault, tick int32) (managed, alone int64) {
	m := v.live
	sqrt := gnsmath.TickMathGetSqrtRatioAtTick(tick)

	// Left alone.
	old := u256.MustFromDecimal(m.OldLiq)
	a0, a1 := principal(m.OldLiq, m.OldLower, m.OldUpper, sqrt)
	rest := since(readSnapshot(v.PoolKey, m.OldLower, m.OldUpper), m.old)
	if lo, up, ok := overlap(m); ok {
		both := since(readSnapshot(v.PoolKey, lo, up), m.both)
		rest = rest.minus(both)
		f0, f1 := both.missed(old, u256.MustFromDecimal(m.NewLiq))
		a0, a1 = sum(a0, afterFee(f0)), sum(a1, afterFee(f1))
	}
	f0, f1 := rest.missed(old, u256.Zero())
	a0, a1 = sum(a0, afterFee(f0)), sum(a1, afterFee(f1))

	// Managed.
	b0, b1 := principal(m.NewLiq, m.NewLower, m.NewUpper, sqrt)
	s0, s1 := principal(m.shadowLiq, m.OldLower, m.OldUpper, sqrt)
	u0, u1, err := position.GetUnclaimedFee(v.ID)
	check(err)
	b0 = sum(b0, s0, u256.NewUintFromInt64(m.Back0), afterFee(u256.MustFromDecimal(u0)))
	b1 = sum(b1, s1, u256.NewUintFromInt64(m.Back1), afterFee(u256.MustFromDecimal(u1)))

	q := v.Rules.QuoteIs0
	return toInt64(value(q, sqrt, b0, b1)), toInt64(value(q, sqrt, a0, a1))
}

func principal(liq string, lower, upper int32, sqrt *u256.Uint) (*u256.Uint, *u256.Uint) {
	return gnsmath.GetAmountsForLiquidity(
		sqrt,
		gnsmath.TickMathGetSqrtRatioAtTick(lower),
		gnsmath.TickMathGetSqrtRatioAtTick(upper),
		u256.MustFromDecimal(liq),
	)
}

// afterFee takes off what GnoSwap keeps when fees are collected.
func afterFee(x *u256.Uint) *u256.Uint {
	return u256.MulDiv(x, u256.NewUint(10000-pool.GetWithdrawalFee()), u256.NewUint(10000))
}

// value adds up two token amounts in the quote token.
func value(quoteIs0 bool, sqrt, a0, a1 *u256.Uint) *u256.Uint {
	if quoteIs0 {
		return sum(a0, convert(false, sqrt, a1))
	}
	return sum(a1, convert(true, sqrt, a0))
}

// convert prices an amount of token0 in token1, or the other way round.
func convert(from0 bool, sqrt, x *u256.Uint) *u256.Uint {
	q96 := new(u256.Uint).Lsh(u256.NewUint(1), 96)
	if from0 {
		return u256.MulDiv(u256.MulDiv(x, sqrt, q96), sqrt, q96)
	}
	return u256.MulDiv(u256.MulDiv(x, q96, sqrt), q96, sqrt)
}

// swapFloor is the least a swap may return under the owner's slippage rule,
// priced from the oracle so that a pushed spot price cannot lower it.
func swapFloor(v *Vault, sell0 bool, avgSqrt *u256.Uint, amountIn int64) int64 {
	keep := 1000000 - int64(v.Fee) - int64(router.GetSwapFee())*100 - v.Rules.SlipBps*100
	if keep < 0 {
		keep = 0
	}
	return muldiv(convert(sell0, avgSqrt, u256.NewUintFromInt64(amountIn)), keep, 1000000)
}

func sub(a, b *u256.Uint) *u256.Uint { return new(u256.Uint).Sub(a, b) }

func sum(xs ...*u256.Uint) *u256.Uint {
	t := u256.Zero()
	for _, x := range xs {
		t = new(u256.Uint).Add(t, x)
	}
	return t
}

func muldiv(x *u256.Uint, num, den int64) int64 {
	return toInt64(u256.MulDiv(x, u256.NewUintFromInt64(num), u256.NewUintFromInt64(den)))
}

func toInt64(x *u256.Uint) int64 {
	if x.Gt(u256.NewUintFromInt64(1 << 62)) {
		panic("amount too large")
	}
	return x.Int64()
}

// ---- Prices

func spotTick(poolKey string) int32 {
	t, err := pool.GetSlot0Tick(poolKey)
	check(err)
	return t
}

// keepsHistory tells whether a pool has room for enough price observations.
// GnoSwap stamps reserved slots, so a slot without a time was never reserved.
func keepsHistory(poolKey string) bool {
	o, err := pool.GetObservationAt(poolKey, minHistory-1)
	return err == nil && o.BlockTimestamp() != 0
}

// recentTick is the average price over the last minute.
func recentTick(poolKey string) int32 {
	t, _, err := pool.OracleConsult(poolKey, recentWindow)
	check(err)
	return t
}

// endTick is the average price over the last minutes of the scoring period,
// however late the settlement is. If the pool no longer remembers that far
// back, the same length of time ending now is used instead.
func endTick(v *Vault) int32 {
	ago := uint32(time.Now().Unix() - v.live.EndsAt)
	c, _, err := pool.Observe(v.PoolKey, []uint32{ago + settleWindow, ago})
	if err != nil {
		t, _, err := pool.OracleConsult(v.PoolKey, settleWindow)
		check(err)
		return t
	}
	d, w := c[1]-c[0], int64(settleWindow)
	t := d / w
	if d < 0 && d%w != 0 {
		t--
	}
	return int32(t)
}
