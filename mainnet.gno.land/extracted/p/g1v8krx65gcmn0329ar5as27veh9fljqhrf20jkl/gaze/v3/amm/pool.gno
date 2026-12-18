// Package amm is the constant product pool engine at the center of Gaze.
//
// It ports the ZAMM singleton AMM core to Gno. A pool holds two share ids of a
// prediction market and keeps a geometric mean liquidity token. Where ZAMM
// accumulates the reserve ratio like Uniswap V2, the pool accumulates the YES
// probability, which is bounded (docs/PORTING.md). The dynamic fee policy of
// package feehook is evaluated inside the pool, which replaces the EVM hook
// callback with a deterministic function call.
//
// The pool also keeps the recent extremes of its price and depth in a fixed
// ring, the vault window of docs/VAULT-SPEC.md D7, which the router sells
// vault shares against.
//
// Derived from z-fi/pm (https://github.com/z-fi/pm), Copyright (c) 2026 zOrg,
// and ZAMM (https://github.com/zammdefi/ZAMM), Copyright (c) 2025 z0r0z, both
// used under the MIT License; the notices are in NOTICE.md in this package.
// The economic design is theirs; the Gno adaptation is described in
// docs/PORTING.md. See README.md for the credit.
package amm

import (
	"math/bits"

	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/errors"
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/feehook"
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/math"
	"gno.land/p/onbloc/uint256/v0"
)

// MinimumLiquidity is locked in the pool on first deposit, as in ZAMM.
func MinimumLiquidity() *uint256.Uint {
	return uint256.NewUint(1000)
}

// ProbabilityScale is the precision of the YES probability that the pool
// accumulates: a probability of one is 10^18.
const ProbabilityScale int64 = 1_000_000_000_000_000_000

// The vault window covers the last WindowSeconds of the pool, W in VAULT-SPEC
// D7, in WindowSlots intervals of WindowInterval seconds: the twelve complete
// intervals of W and the current partial one. A read covers the intervals that
// overlap the last W seconds, so it can reach back less than one interval
// further than W.
const (
	WindowInterval int64 = 150
	WindowSlots          = 13
	WindowSeconds        = (WindowSlots - 1) * WindowInterval
)

// A slot of the vault window takes slotValues entries of Pool.window: the
// interval it holds (a block time divided by WindowInterval, or -1 while the
// slot is empty), the highest probability of token0 in the interval in basis
// points rounded up, the lowest rounded down, and the smallest reserve.
const (
	slotInterval = iota
	slotHigh
	slotLow
	slotDepth
	slotValues
)

// Hook is the per pool prediction market policy record. It replaces the EVM
// transient storage caches: values live with the pool and the pool realm resets
// them as part of each swap call.
type Hook struct {
	Active      bool
	MarketId    string
	YesIsToken0 bool
	Start       int64
	Config      feehook.Config
	State       feehook.MarketState
	History     feehook.History
}

// Pool is the persisted state of one liquidity pool.
type Pool struct {
	Id    string
	Id0   string
	Id1   string
	FeeId string

	Reserve0 *uint256.Uint
	Reserve1 *uint256.Uint
	// BlockTimestampLast is the block time of the last update, in full seconds.
	BlockTimestampLast int64
	// YesCumulative adds up the YES probability, with ProbabilityScale
	// precision, times the seconds it held. It advances only while both
	// reserves are non zero.
	YesCumulative *uint256.Uint
	KLast         *uint256.Uint
	Supply        *uint256.Uint

	// YesCumulativeAtClose is the accumulator at the market close. The first
	// update after the close sets it, because that update moves the stored
	// accumulator past the close.
	YesCumulativeAtClose *uint256.Uint

	// OpenHeight is the block of the latest update, and OpenYesBps the YES
	// probability in basis points before the first update of that block: the
	// price at the end of the previous block, which no update in the block
	// changes.
	OpenHeight int64
	OpenYesBps int64

	// windowStart is the block time from which the pool has held reserves on
	// both sides under its current price orientation, and window the ring of
	// the vault window: WindowSlots slots of slotValues entries. One array
	// keeps the ring in one stored object.
	windowStart int64
	window      [WindowSlots * slotValues]int64

	Hook Hook
}

// NewPool creates an empty pool for the ordered id pair.
func NewPool(id0, id1, feeId string) *Pool {
	return &Pool{
		Id0:           id0,
		Id1:           id1,
		FeeId:         feeId,
		Reserve0:      uint256.Zero(),
		Reserve1:      uint256.Zero(),
		YesCumulative: uint256.Zero(),
		KLast:         uint256.Zero(),
		Supply:        uint256.Zero(),

		YesCumulativeAtClose: uint256.Zero(),
	}
}

// Clone returns a copy of the pool that shares no amount with it, so a change
// to the copy leaves the pool as it was.
func (p *Pool) Clone() *Pool {
	c := *p
	c.Reserve0 = p.Reserve0.Clone()
	c.Reserve1 = p.Reserve1.Clone()
	c.YesCumulative = p.YesCumulative.Clone()
	c.YesCumulativeAtClose = p.YesCumulativeAtClose.Clone()
	c.KLast = p.KLast.Clone()
	c.Supply = p.Supply.Clone()
	return &c
}

// IsEmpty reports whether the pool has no liquidity.
func (p *Pool) IsEmpty() bool {
	return p.Supply.IsZero()
}

// Reserves returns both reserves.
func (p *Pool) Reserves() (*uint256.Uint, *uint256.Uint) {
	return p.Reserve0, p.Reserve1
}

// ReserveFor returns the reserve of the supplied id.
func (p *Pool) ReserveFor(id string) *uint256.Uint {
	if id == p.Id0 {
		return p.Reserve0
	}
	return p.Reserve1
}

// SpotPriceBps returns the price of id0 in basis points of the total pool, which
// is the quantity the prediction market treats as the probability of token0.
func (p *Pool) SpotPriceBps() int64 {
	return feehook.ProbabilityBps(p.Reserve0, p.Reserve1)
}

// CurrentFeeBps evaluates the pool fee policy. It returns feehook.Halted when a
// swap must be rejected.
func (p *Pool) CurrentFeeBps(now int64) int64 {
	if !p.Hook.Active {
		return 0
	}
	return feehook.ComputeFee(p.Hook.Config, feehook.Meta{
		Start:       p.Hook.Start,
		Active:      true,
		YesIsToken0: p.Hook.YesIsToken0,
	}, p.Hook.State, p.Reserve0, p.Reserve1, &p.Hook.History, now)
}

// yesIsToken0 reports whether token0 is the YES share. A pool without a market
// treats token0 as YES, as its price impact limit does.
func (p *Pool) yesIsToken0() bool {
	return !p.Hook.Active || p.Hook.YesIsToken0
}

// YesProbability returns the probability of YES at the current reserves, the NO
// reserve over both reserves, with ProbabilityScale precision. The pool must
// hold liquidity.
func (p *Pool) YesProbability() *uint256.Uint {
	yes, no := feehook.Reserves(p.yesIsToken0(), p.Reserve0, p.Reserve1)
	return math.MulDiv(no, math.I64(ProbabilityScale), math.Add(yes, no))
}

// YesBps returns the probability of YES at the current reserves in basis
// points, rounded down, or 5000 while the pool is empty.
func (p *Pool) YesBps() int64 {
	yes, no := feehook.Reserves(p.yesIsToken0(), p.Reserve0, p.Reserve1)
	return feehook.ProbabilityBps(yes, no)
}

// BlockOpenYesBps returns the YES probability in basis points before the first
// update of the block at height: the value that update recorded, or the current
// probability while the block has no update.
func (p *Pool) BlockOpenYesBps(height int64) int64 {
	if p.OpenHeight == height {
		return p.OpenYesBps
	}
	return p.YesBps()
}

// CumulativeAt extends the YES accumulator through idle time at the current
// probability without writing it. Times are full seconds: ZAMM keeps them modulo
// 2^32, which wraps in 2106, and a wrapped time compared with the unwrapped close
// broke the value at the close. now must not precede the last update.
func (p *Pool) CumulativeAt(now int64) *uint256.Uint {
	elapsed := now - p.BlockTimestampLast
	if elapsed == 0 || p.Reserve0.IsZero() || p.Reserve1.IsZero() {
		return p.YesCumulative.Clone()
	}
	return math.Add(p.YesCumulative, math.Mul(p.YesProbability(), math.I64(elapsed)))
}

// Update adds the probability of the previous interval to the accumulator and
// records the change in the vault window before replacing the reserves. Every
// change of the reserves goes through it. now and height are the block time
// and height; the first update of a block records the probability before it.
func (p *Pool) Update(balance0, balance1 *uint256.Uint, now, height int64) {
	if balance0.Gt(uint256.NewUint(uint64(math.MaxUint112))) ||
		balance1.Gt(uint256.NewUint(uint64(math.MaxUint112))) {
		errors.Fail(errors.State, "reserve exceeds uint112")
	}
	if height != p.OpenHeight {
		p.OpenHeight = height
		p.OpenYesBps = p.YesBps()
	}
	closeAt := p.Hook.State.Close
	if closeAt != 0 && p.BlockTimestampLast <= closeAt && closeAt < now {
		p.YesCumulativeAtClose = p.CumulativeAt(closeAt)
	}
	p.YesCumulative = p.CumulativeAt(now)
	p.recordWindow(balance0, balance1, now)
	p.BlockTimestampLast = now
	p.Reserve0 = balance0.Clone()
	p.Reserve1 = balance1.Clone()
}

// CumulativeAtClose returns the YES accumulator at the market close, for a pool
// whose market has closed. Swaps stop at the close, but liquidity can still be
// added and removed, and each of those updates moves the stored accumulator
// past the close and changes the reserves by rounding. Until the first such
// update the value extends the stored accumulator at the current reserves;
// after it, it is the value that update kept.
func (p *Pool) CumulativeAtClose() *uint256.Uint {
	closeAt := p.Hook.State.Close
	if p.BlockTimestampLast <= closeAt {
		return p.CumulativeAt(closeAt)
	}
	return p.YesCumulativeAtClose.Clone()
}

// TwapBetween converts two observations of the YES accumulator to the average
// YES probability between them, in basis points rounded down. The probability
// lies in [0, 1], so a second at any price moves the average by at most one
// second's share of the period.
func TwapBetween(start, end *uint256.Uint, lastTimestamp, now int64) int64 {
	if now <= lastTimestamp {
		return 0
	}
	elapsed := math.Mul(math.I64(now-lastTimestamp), math.I64(ProbabilityScale))
	return math.ToInt64(math.MulDiv(math.Sub(end, start), math.I64(math.BPS), elapsed))
}

// live reports whether the pool holds reserves on both sides. No other state
// has a price.
func (p *Pool) live() bool {
	return !p.Reserve0.IsZero() && !p.Reserve1.IsZero()
}

// recordWindow adds a change of the reserves to balance0 and balance1 at now to
// the vault window. The slot of the interval that holds now takes the state
// before the change and the state after it, so a read sees every state the
// pool held, also one that lasted no time between two updates of one block. A
// state that lasts across intervals needs no write: it is the state before
// the next change, or the current state. A change from a state without
// reserves on both sides starts the window again, and a change to such a
// state records nothing, since the window is not ready while it lasts.
func (p *Pool) recordWindow(balance0, balance1 *uint256.Uint, now int64) {
	if balance0.IsZero() || balance1.IsZero() {
		return
	}
	if !p.live() {
		p.startWindow(balance0, balance1, now)
		return
	}
	p.observe(p.Reserve0, p.Reserve1, now)
	p.observe(balance0, balance1, now)
}

// startWindow empties the vault window and starts it at now with the state r0,
// r1. The window is ready WindowSeconds later if the pool keeps reserves on
// both sides and its orientation that long.
func (p *Pool) startWindow(r0, r1 *uint256.Uint, now int64) {
	for at := 0; at < len(p.window); at += slotValues {
		p.window[at+slotInterval] = -1
	}
	p.windowStart = now
	p.observe(r0, r1, now)
}

// RestartWindow starts the vault window again at now from the current
// reserves, as the first liquidity of a pool does. The pool realm calls it
// when a market turns the price orientation of a pool that holds liquidity
// around. A pool without reserves on both sides starts its window with its
// next liquidity.
func (p *Pool) RestartWindow(now int64) {
	if p.live() {
		p.startWindow(p.Reserve0, p.Reserve1, now)
	}
}

// observe widens the slot of the interval that holds now to a state r0, r1. A
// slot that holds an older interval starts over from the state.
func (p *Pool) observe(r0, r1 *uint256.Uint, now int64) {
	low, high, depth := windowState(r0, r1)
	interval := now / WindowInterval
	at := int(interval%WindowSlots) * slotValues
	if p.window[at+slotInterval] != interval {
		p.window[at+slotInterval] = interval
		p.window[at+slotHigh] = high
		p.window[at+slotLow] = low
		p.window[at+slotDepth] = depth
		return
	}
	if high > p.window[at+slotHigh] {
		p.window[at+slotHigh] = high
	}
	if low < p.window[at+slotLow] {
		p.window[at+slotLow] = low
	}
	if depth < p.window[at+slotDepth] {
		p.window[at+slotDepth] = depth
	}
}

// windowState returns the probability of token0, the token1 reserve over both
// reserves, in basis points rounded down and rounded up, and the smaller
// reserve, for a state with reserves on both sides. Update caps each reserve at
// math.MaxUint112, an int64 constant, so the reserves and their sum fit in 64
// bits and the product with 10,000 in 128.
func windowState(r0, r1 *uint256.Uint) (low, high, depth int64) {
	a, b := r0.Uint64(), r1.Uint64()
	hi, lo := bits.Mul64(b, uint64(math.BPS))
	q, rem := bits.Div64(hi, lo, a+b)
	low, high = int64(q), int64(q)
	if rem != 0 {
		high++
	}
	if a < b {
		return low, high, int64(a)
	}
	return low, high, int64(b)
}

// VaultWindow returns the vault window at now: the highest YES probability in
// basis points rounded up, the lowest rounded down, and the smallest reserve on
// either side, over every state the pool held from WindowSeconds before now,
// the current reserves included. The first interval it reads can reach back
// less than WindowInterval seconds further. ready is false until the pool has
// held reserves on both sides under its current orientation for
// WindowSeconds; the result then bounds nothing: 10,000, 0 and zero depth.
// The depth is a new value. now must not precede the last update.
func (p *Pool) VaultWindow(now int64) (yesHighBps, yesLowBps int64, depth *uint256.Uint, ready bool) {
	if !p.live() || now-p.windowStart < WindowSeconds {
		return math.BPS, 0, uint256.Zero(), false
	}
	low, high, least := windowState(p.Reserve0, p.Reserve1)
	// Starting the window empties every slot, so a slot that holds an interval
	// was written after the start. The start, a block time, lies at least
	// WindowSeconds before now, so first is not negative and an empty slot
	// (-1) falls below it.
	first := now/WindowInterval - (WindowSlots - 1)
	for at := 0; at < len(p.window); at += slotValues {
		if p.window[at+slotInterval] < first {
			continue
		}
		if p.window[at+slotHigh] > high {
			high = p.window[at+slotHigh]
		}
		if p.window[at+slotLow] < low {
			low = p.window[at+slotLow]
		}
		if p.window[at+slotDepth] < least {
			least = p.window[at+slotDepth]
		}
	}
	if !p.yesIsToken0() {
		high, low = math.BPS-low, math.BPS-high
	}
	return high, low, uint256.NewUint(uint64(least)), true
}

// AmountOut computes the exact input quote without mutating the pool.
func (p *Pool) AmountOut(amountIn *uint256.Uint, zeroForOne bool, feeBps int64) *uint256.Uint {
	if zeroForOne {
		return feehook.AmountOutExactIn(amountIn, p.Reserve0, p.Reserve1, feeBps)
	}
	return feehook.AmountOutExactIn(amountIn, p.Reserve1, p.Reserve0, feeBps)
}

// AmountIn computes the exact output quote without mutating the pool.
func (p *Pool) AmountIn(amountOut *uint256.Uint, zeroForOne bool, feeBps int64) *uint256.Uint {
	reserveIn := p.Reserve0
	reserveOut := p.Reserve1
	if !zeroForOne {
		reserveIn = p.Reserve1
		reserveOut = p.Reserve0
	}
	if amountOut.IsZero() || reserveOut.Lte(amountOut) || feeBps >= math.BPS {
		return uint256.Zero()
	}
	numerator := math.Mul(math.Mul(reserveIn, amountOut), math.I64(math.BPS))
	denominator := math.Mul(math.Sub(reserveOut, amountOut), math.I64(math.BPS-feeBps))
	return math.Add(math.Div(numerator, denominator), uint256.One())
}

// AddLiquidity deposits the optimal amounts for the current reserves and mints
// liquidity. It returns the amounts actually used and the liquidity minted. now
// and height are the block time and height.
func (p *Pool) AddLiquidity(
	amount0Desired, amount1Desired, amount0Min, amount1Min *uint256.Uint, now, height int64,
) (*uint256.Uint, *uint256.Uint, *uint256.Uint) {
	var amount0 *uint256.Uint
	var amount1 *uint256.Uint

	if p.Supply.IsZero() {
		amount0 = amount0Desired.Clone()
		amount1 = amount1Desired.Clone()
	} else {
		amount1Optimal := math.MulDiv(amount0Desired, p.Reserve1, p.Reserve0)
		if amount1Optimal.Lte(amount1Desired) {
			if amount1Optimal.Lt(amount1Min) {
				errors.Fail(errors.State, "insufficient amount1")
			}
			amount0 = amount0Desired.Clone()
			amount1 = amount1Optimal
		} else {
			amount0Optimal := math.MulDiv(amount1Desired, p.Reserve0, p.Reserve1)
			if amount0Optimal.Gt(amount0Desired) {
				errors.Fail(errors.State, "liquidity amount exceeds desired")
			}
			if amount0Optimal.Lt(amount0Min) {
				errors.Fail(errors.State, "insufficient amount0")
			}
			amount0 = amount0Optimal
			amount1 = amount1Desired.Clone()
		}
	}

	var liquidity *uint256.Uint
	if p.Supply.IsZero() {
		product := math.Mul(amount0, amount1)
		root := math.Sqrt(product)
		if root.Lte(MinimumLiquidity()) {
			errors.Fail(errors.State, "insufficient liquidity minted")
		}
		liquidity = math.Sub(root, MinimumLiquidity())
		p.Supply = math.Add(liquidity, MinimumLiquidity())
		p.KLast = math.Mul(amount0, amount1)
	} else {
		l0 := math.MulDiv(amount0, p.Supply, p.Reserve0)
		l1 := math.MulDiv(amount1, p.Supply, p.Reserve1)
		liquidity = math.Min(l0, l1)
		if liquidity.IsZero() {
			errors.Fail(errors.State, "insufficient liquidity minted")
		}
		p.Supply = math.Add(p.Supply, liquidity)
	}

	p.Update(math.Add(p.Reserve0, amount0), math.Add(p.Reserve1, amount1), now, height)
	return amount0, amount1, liquidity
}

// RemoveLiquidity burns liquidity and returns the underlying amounts. now and
// height are the block time and height. Rounding can move the price, and the
// smaller reserves lower the depth of the vault window at once, so the
// removal goes through Update: it accrues the elapsed interval at the old
// reserves and records both states in the window.
func (p *Pool) RemoveLiquidity(
	liquidity, amount0Min, amount1Min *uint256.Uint, now, height int64,
) (*uint256.Uint, *uint256.Uint) {
	if liquidity.IsZero() || p.Supply.IsZero() || liquidity.Gt(p.Supply) {
		errors.Fail(errors.State, "invalid liquidity amount")
	}
	amount0 := math.MulDiv(liquidity, p.Reserve0, p.Supply)
	amount1 := math.MulDiv(liquidity, p.Reserve1, p.Supply)
	if amount0.Lt(amount0Min) || amount1.Lt(amount1Min) {
		errors.Fail(errors.State, "insufficient output amount")
	}
	p.Supply = math.Sub(p.Supply, liquidity)
	p.Update(math.Sub(p.Reserve0, amount0), math.Sub(p.Reserve1, amount1), now, height)
	return amount0, amount1
}

// SwapExactIn executes a swap and returns the output amount after mutating the
// pool reserves. now and height are the block time and height.
func (p *Pool) SwapExactIn(
	amountIn, amountOutMin *uint256.Uint, zeroForOne bool, feeBps int64, now, height int64,
) *uint256.Uint {
	if amountIn.IsZero() {
		errors.Fail(errors.State, "insufficient input amount")
	}
	amountOut := p.AmountOut(amountIn, zeroForOne, feeBps)
	if amountOut.IsZero() {
		errors.Fail(errors.State, "insufficient output amount")
	}
	if amountOut.Lt(amountOutMin) {
		errors.Fail(errors.State, "output below minimum")
	}
	reserveOut := p.Reserve1
	if !zeroForOne {
		reserveOut = p.Reserve0
	}
	if amountOut.Gte(reserveOut) {
		errors.Fail(errors.State, "insufficient liquidity")
	}
	if zeroForOne {
		p.Update(math.Add(p.Reserve0, amountIn), math.Sub(p.Reserve1, amountOut), now, height)
	} else {
		p.Update(math.Sub(p.Reserve0, amountOut), math.Add(p.Reserve1, amountIn), now, height)
	}
	return amountOut
}

// SwapExactOut executes a swap for an exact output and returns the input spent.
// now and height are the block time and height.
func (p *Pool) SwapExactOut(
	amountOut, amountInMax *uint256.Uint, zeroForOne bool, feeBps int64, now, height int64,
) *uint256.Uint {
	amountIn := p.AmountIn(amountOut, zeroForOne, feeBps)
	if amountIn.IsZero() {
		errors.Fail(errors.State, "insufficient input amount")
	}
	if amountIn.Gt(amountInMax) {
		errors.Fail(errors.State, "required input above maximum")
	}
	reserveOut := p.Reserve1
	if !zeroForOne {
		reserveOut = p.Reserve0
	}
	if amountOut.Gte(reserveOut) {
		errors.Fail(errors.State, "insufficient liquidity")
	}
	if zeroForOne {
		p.Update(math.Add(p.Reserve0, amountIn), math.Sub(p.Reserve1, amountOut), now, height)
	} else {
		p.Update(math.Sub(p.Reserve0, amountOut), math.Add(p.Reserve1, amountIn), now, height)
	}
	return amountIn
}

// RecordSnapshot stores the current probability in the volatility buffer.
func (p *Pool) RecordSnapshot(now, block int64) {
	if !p.Hook.Active {
		return
	}
	p.Hook.History.Record(now, block, p.SpotPriceBps())
}

// EnforcePriceImpact aborts a swap that would push the probability further than
// the policy allows. The source contract installs this ceiling in its after hook,
// where a swap that breaches the limit reverts the whole transaction, so every
// swap path carries the limit and not only the router.
func (p *Pool) EnforcePriceImpact(amountIn *uint256.Uint, zeroForOne bool, feeBps int64) {
	if !p.Hook.Active {
		return
	}
	c := p.Hook.Config
	if !c.Enabled(feehook.FlagPriceImpact) || c.MaxPriceImpactBps <= 0 {
		return
	}
	if p.PriceImpactBps(amountIn, zeroForOne, feeBps) > c.MaxPriceImpactBps {
		errors.Fail(errors.State, "PRICE_IMPACT price impact above the ceiling")
	}
}

// PriceImpactBps returns the probability change caused by a hypothetical swap.
func (p *Pool) PriceImpactBps(amountIn *uint256.Uint, zeroForOne bool, feeBps int64) int64 {
	after := p.AmountOut(amountIn, zeroForOne, feeBps)
	r0 := p.Reserve0
	r1 := p.Reserve1
	var r0After *uint256.Uint
	var r1After *uint256.Uint
	if zeroForOne {
		r0After = math.Add(r0, amountIn)
		r1After = math.Sub(r1, after)
	} else {
		r0After = math.Sub(r0, after)
		r1After = math.Add(r1, amountIn)
	}
	return feehook.PriceImpactBps(p.yesIsToken0(), r0, r1, r0After, r1After)
}
