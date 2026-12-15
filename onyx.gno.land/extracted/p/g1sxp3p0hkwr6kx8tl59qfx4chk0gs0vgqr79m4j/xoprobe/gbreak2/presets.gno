package gbreak2

import "math/bits"

// Presets (guard v2): ready-made rule sets for lending, perps and swaps.
// Each returns a rule verdict and a reason; the realm then runs Gate (or
// GateShadow) so a model can only tighten it. Flows that must always go
// through (repay, deposit, closing a position, liquidation) are never
// refused here: a breaker that blocks them would brick the protocol.

const (
	BreakerUtil     = "breaker: utilisation over the limit"
	BreakerLiqBurst = "breaker: liquidation burst"

	LendingOverCap     = "lending: over the per-borrow cap"
	LendingNoLiquidity = "lending: not enough liquidity"
	LendingOverUtil    = "lending: over the utilisation limit"
	LendingHighUtil    = "lending: high utilisation, held for review"
	PerpsOverCap       = "perps: over the position cap"
	PerpsLargePosition = "perps: large position, held for review"
	SwapsEmptyPool     = "swaps: empty pool"
	SwapsTooLarge      = "swaps: trade too large for the pool"
	SwapsLargeTrade    = "swaps: large trade, held for review"
)

// overBps reports a*10000 > bps*x for a, x, bps >= 0, exactly (128-bit).
func overBps(a, x, bps int64) bool {
	h1, l1 := bits.Mul64(uint64(a), 10000)
	h2, l2 := bits.Mul64(uint64(bps), uint64(x))
	return h1 > h2 || (h1 == h2 && l1 > l2)
}

func checkBps(review, maxBps int64) {
	if review <= 0 || review > maxBps || maxBps > 10000 {
		panic("preset: bad bps")
	}
}

// Record adds an outflow that has already happened (or must happen) and
// trips the breaker if the window is now over MaxOut. It never refuses: a
// time before the latest one seen is counted at the latest one.
func (b *Breaker) Record(amount, t int64) string {
	checkAmount(amount)
	if t < b.LastT {
		t = b.LastT
	}
	k := b.bucket(t)
	addOut(k, amount)
	if !b.Paused && b.MaxOut > 0 && b.WindowOut(t) > b.MaxOut {
		return b.trip(BreakerOutflow, t)
	}
	return ""
}

// wouldExceed reports whether amount more outflow at t goes over MaxOut.
func (b *Breaker) wouldExceed(amount, t int64) bool {
	return b.MaxOut > 0 && amount > b.MaxOut-b.WindowOut(t)
}

// ---- lending ----

// Lending: per-borrow cap, utilisation hold and limit, outflow window.
type Lending struct {
	B             *Breaker
	MaxBorrow     int64
	ReviewUtilBps int64 // above this a borrow is held for review
	MaxUtilBps    int64 // above this a borrow is refused; Observe trips the breaker
}

func NewLending(b *Breaker, maxBorrow, reviewUtilBps, maxUtilBps int64) *Lending {
	if b == nil || maxBorrow <= 0 {
		panic("preset: bad lending")
	}
	checkBps(reviewUtilBps, maxUtilBps)
	return &Lending{B: b, MaxBorrow: maxBorrow, ReviewUtilBps: reviewUtilBps, MaxUtilBps: maxUtilBps}
}

// Borrow judges a borrow of amount from a pool with borrowed of supplied
// lent out. Call it after the collateral check: an amount that would take
// the outflow window over its limit trips the breaker. It records nothing;
// call CommitBorrow when the money moves.
func (l *Lending) Borrow(amount, borrowed, supplied, t int64) (int, string) {
	if amount <= 0 || borrowed < 0 || supplied < 0 {
		panic("preset: bad amounts")
	}
	if l.B.Paused {
		return Block, BreakerPaused
	}
	if amount > l.MaxBorrow {
		return Block, LendingOverCap
	}
	if amount > supplied-borrowed {
		return Block, LendingNoLiquidity
	}
	after := borrowed + amount // <= supplied: no overflow
	if overBps(after, supplied, l.MaxUtilBps) {
		return Block, LendingOverUtil
	}
	l.B.bucket(t)
	if l.B.wouldExceed(amount, t) {
		return Block, l.B.trip(BreakerOutflow, t)
	}
	if overBps(after, supplied, l.ReviewUtilBps) {
		return Review, LendingHighUtil
	}
	return Allow, ""
}

// CommitBorrow records a borrow that is being paid out.
func (l *Lending) CommitBorrow(amount, t int64) string { return l.B.Record(amount, t) }

// Observe is the utilisation breaker: call it after any change to borrowed
// or supplied (withdrawals, interest, bad debt). Over MaxUtilBps it trips.
func (l *Lending) Observe(borrowed, supplied, t int64) string {
	if borrowed < 0 || supplied < 0 {
		panic("preset: bad amounts")
	}
	if l.B.Paused {
		return ""
	}
	if overBps(borrowed, supplied, l.MaxUtilBps) { // also covers borrowed > supplied
		return l.B.trip(BreakerUtil, t)
	}
	return ""
}

// ---- perps ----

// Perps: position cap per account; a liquidation burst or a mark-price
// move in the window pauses new opens. Closing and liquidating go on.
type Perps struct {
	B              *Breaker // MaxOut = liquidated notional per window; MaxMoveBps = mark move
	ReviewPosition int64
	MaxPosition    int64
}

func NewPerps(b *Breaker, reviewPosition, maxPosition int64) *Perps {
	if b == nil || reviewPosition <= 0 || reviewPosition > maxPosition {
		panic("preset: bad perps")
	}
	return &Perps{B: b, ReviewPosition: reviewPosition, MaxPosition: maxPosition}
}

// Open judges growing a position of size current by size (notional).
func (p *Perps) Open(size, current int64) (int, string) {
	if size <= 0 || current < 0 {
		panic("preset: bad amounts")
	}
	if p.B.Paused {
		return Block, BreakerPaused
	}
	if size > p.MaxPosition-current {
		return Block, PerpsOverCap
	}
	if size > p.ReviewPosition-current {
		return Review, PerpsLargePosition
	}
	return Allow, ""
}

// Liquidation records liquidated notional. It never refuses; over the
// window limit it trips the breaker (BreakerLiqBurst).
func (p *Perps) Liquidation(notional, t int64) string {
	if p.B.Record(notional, t) != "" {
		p.B.Reason = BreakerLiqBurst
		return BreakerLiqBurst
	}
	return ""
}

// Mark records the mark price (price-move breaker).
func (p *Perps) Mark(price, t int64) string { return p.B.Price(price, t) }

// ---- swaps ----

// Swaps: trade size against the pool's input reserve; the realized output
// and the post-trade price feed the window breaker (price impact).
type Swaps struct {
	B              *Breaker // MaxOut = output per window; MaxMoveBps = price move
	ReviewTradeBps int64
	MaxTradeBps    int64
}

func NewSwaps(b *Breaker, reviewTradeBps, maxTradeBps int64) *Swaps {
	if b == nil {
		panic("preset: bad swaps")
	}
	checkBps(reviewTradeBps, maxTradeBps)
	return &Swaps{B: b, ReviewTradeBps: reviewTradeBps, MaxTradeBps: maxTradeBps}
}

// Swap judges putting amountIn into a pool holding reserveIn.
func (s *Swaps) Swap(amountIn, reserveIn int64) (int, string) {
	if amountIn <= 0 || reserveIn < 0 {
		panic("preset: bad amounts")
	}
	if s.B.Paused {
		return Block, BreakerPaused
	}
	if reserveIn == 0 {
		return Block, SwapsEmptyPool
	}
	if overBps(amountIn, reserveIn, s.MaxTradeBps) {
		return Block, SwapsTooLarge
	}
	if overBps(amountIn, reserveIn, s.ReviewTradeBps) {
		return Review, SwapsLargeTrade
	}
	return Allow, ""
}

// Executed records a swap that went through: its output and the pool price
// after it. Over either window limit the breaker trips for later swaps.
func (s *Swaps) Executed(amountOut, price, t int64) string {
	r := s.B.Record(amountOut, t)
	if p := s.B.Price(price, t); r == "" {
		r = p
	}
	return r
}
