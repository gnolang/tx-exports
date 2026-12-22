package idox_cdp_solo

import (
	"chain"
	"chain/runtime"
	"errors"
	"strconv"
)

const (
	TWAPRingSize     = 24   // 24 checkpoint slots per pool
	MinSampleGapBlk  = 30   // >= 30 blocks (~1 min) between samples; blocks burst flushing
	MinTWAPWindowBlk = 300  // >= 300 blocks (~10 min) minimum TWAP window
	MaxStalenessBlk  = 1800 // Fail closed if latest observation is > ~1 hr old
	MaxSpotDriftTick = 300  // ~3% max divergence between spot tick and TWAP tick

	q63One = uint64(1) << 63
)

// GnoSwapPoolReader is the thin read-only bridge to gno.land/r/gnoswap/pool.
type GnoSwapPoolReader interface {
	GetSpotTick(poolPair string) (int32, error)
	IsQuoteToken0(poolPair string) (bool, error)
}

type TickObs struct {
	Height         int64
	TickCumulative int64 // sum(tick * deltaBlocks)
}

type PoolRing struct {
	Slots [TWAPRingSize]TickObs
	Head  int
	Count int
}

type GnoSwapTWAPOracle struct {
	reader   GnoSwapPoolReader
	rings    map[string]*PoolRing
	heightFn func() int64 // defaults to runtime.ChainHeight; overridable in unit tests
}

var _ LPPriceOracle = (*GnoSwapTWAPOracle)(nil)

func NewGnoSwapTWAPOracle(reader GnoSwapPoolReader) *GnoSwapTWAPOracle {
	return &GnoSwapTWAPOracle{
		reader: reader,
		rings:  map[string]*PoolRing{},
	}
}

func (o *GnoSwapTWAPOracle) nowHeight() int64 {
	if o.heightFn != nil {
		return o.heightFn()
	}
	return runtime.ChainHeight()
}

// PokeTWAP records a new cumulative-tick observation once at least MinSampleGapBlk
// blocks have elapsed since the previous sample. Returns true when a sample is written.
func (o *GnoSwapTWAPOracle) PokeTWAP(poolPair string) (bool, error) {
	if o.reader == nil {
		return false, errors.New("pool reader not configured")
	}
	spotTick, err := o.reader.GetSpotTick(poolPair)
	if err != nil {
		return false, err
	}
	if spotTick < AbsoluteMinTick || spotTick > AbsoluteMaxTick {
		return false, errors.New("spot tick out of bounds")
	}

	now := o.nowHeight()
	r, ok := o.rings[poolPair]
	if !ok {
		r = &PoolRing{}
		o.rings[poolPair] = r
		r.Slots[0] = TickObs{Height: now, TickCumulative: 0}
		r.Head = 0
		r.Count = 1
		return true, nil
	}

	latest := r.Slots[r.Head]
	deltaBlk := now - latest.Height
	if deltaBlk < MinSampleGapBlk {
		return false, nil
	}

	nextHead := (r.Head + 1) % TWAPRingSize
	r.Slots[nextHead] = TickObs{
		Height:         now,
		TickCumulative: latest.TickCumulative + int64(spotTick)*deltaBlk,
	}
	r.Head = nextHead
	if r.Count < TWAPRingSize {
		r.Count++
	}
	return true, nil
}

// TWAPTick returns the block-weighted average tick over >= MinTWAPWindowBlk blocks.
// Fails closed if observations are immature, stale, or spot diverges > MaxSpotDriftTick.
func (o *GnoSwapTWAPOracle) TWAPTick(poolPair string) (int32, error) {
	if o.reader == nil {
		return 0, errors.New("pool reader not configured")
	}
	r, ok := o.rings[poolPair]
	if !ok || r.Count < 2 {
		return 0, errors.New("insufficient TWAP observations")
	}

	now := o.nowHeight()
	latest := r.Slots[r.Head]
	if now-latest.Height > MaxStalenessBlk {
		return 0, errors.New("TWAP observation is stale; call PokeTWAP")
	}

	var anchor TickObs
	found := false
	for i := 1; i < r.Count; i++ {
		idx := (r.Head - i + TWAPRingSize) % TWAPRingSize
		cand := r.Slots[idx]
		if latest.Height-cand.Height >= MinTWAPWindowBlk {
			anchor = cand
			found = true
			break
		}
	}
	if !found {
		return 0, errors.New("TWAP window not yet mature")
	}

	span := latest.Height - anchor.Height
	twapTick := int32((latest.TickCumulative - anchor.TickCumulative) / span)

	spotTick, err := o.reader.GetSpotTick(poolPair)
	if err != nil {
		return 0, err
	}
	drift := spotTick - twapTick
	if drift < 0 {
		drift = -drift
	}
	if drift > MaxSpotDriftTick {
		return 0, errors.New("spot-vs-TWAP drift exceeded circuit breaker")
	}

	return twapTick, nil
}

// ValueFullRangeAtTick computes full-range LP value denominated in the quote asset
// using exact 128-bit Q63 math: V = 2 * L * sqrt(1.0001^effectiveTick).
// Pass effectiveTick = -twapTick whenever the quote asset (wugnot) is token0.
func ValueFullRangeAtTick(liquidity int64, effectiveTick int32) (int64, error) {
	if liquidity <= 0 {
		return 0, errors.New("liquidity must be positive")
	}
	ratio, err := SqrtNegRatioAtTickQ63(effectiveTick)
	if err != nil {
		return 0, err
	}
	if ratio == 0 {
		return 0, errors.New("tick exceeds Q63 valuation precision")
	}

	if effectiveTick <= 0 {
		twoL := uint64(liquidity) << 1
		hi, lo := mul64(twoL, ratio)
		if hi >= (uint64(1) << 62) {
			return 0, errors.New("computed LP valuation overflows int64")
		}
		val := int64((hi << 1) | (lo >> 63))
		if val <= 0 {
			return 0, errors.New("computed LP valuation non-positive")
		}
		return val, nil
	}

	q, _, ok := div128(uint64(liquidity), 0, ratio)
	if !ok || q >= q63One || q == 0 {
		return 0, errors.New("computed LP valuation out of int64 range")
	}
	return int64(q), nil
}

// ValueFullRangeLP implements LPPriceOracle, automatically inverting the tick when
// the quote asset (wugnot) is token0 (e.g. wugnot:GNS pools).
func (o *GnoSwapTWAPOracle) ValueFullRangeLP(poolPair string, liquidity int64) (int64, error) {
	twapTick, err := o.TWAPTick(poolPair)
	if err != nil {
		return 0, err
	}
	quoteIsToken0, err := o.reader.IsQuoteToken0(poolPair)
	if err != nil {
		return 0, err
	}
	effectiveTick := twapTick
	if quoteIsToken0 {
		effectiveTick = -twapTick
	}
	return ValueFullRangeAtTick(liquidity, effectiveTick)
}

// PokeTWAP is the permissionless realm entrypoint allowing any caller to refresh
// the on-chain TWAP ring buffer for a pool pair.
type twapPoker interface {
	PokeTWAP(poolPair string) (bool, error)
}

func PokeTWAP(cur realm, poolPair string) bool {
	poker, ok := priceOracle.(twapPoker)
	if !ok || poker == nil {
		panic("TWAP oracle not active")
	}
	recorded, err := poker.PokeTWAP(poolPair)
	if err != nil {
		panic("PokeTWAP failed: " + err.Error())
	}
	if recorded {
		chain.Emit("cdp_twap_poked", "pair", poolPair, "height", strconv.FormatInt(runtime.ChainHeight(), 10))
	}
	return recorded
}

// --- Zero-Import 128-Bit Q63 Fixed-Point Tick Math ---

var (
	tickPowQ63   [20]uint64 // tickPowQ63[k] = round(1.0001^(-(2^k)/2) * 2^63)
	tickTabReady bool
)

func mul64(x, y uint64) (hi, lo uint64) {
	const m = 1<<32 - 1
	x0, x1 := x&m, x>>32
	y0, y1 := y&m, y>>32
	w0 := x0 * y0
	t := x1*y0 + w0>>32
	w1 := (t & m) + x0*y1
	return x1*y1 + t>>32 + w1>>32, x * y
}

func mulQ63(a, b uint64) uint64 {
	hi, lo := mul64(a, b)
	lo2 := lo + (uint64(1) << 62)
	if lo2 < lo {
		hi++
	}
	return (hi << 1) | (lo2 >> 63)
}

func div128(hi, lo, d uint64) (uint64, uint64, bool) {
	if d == 0 || hi >= d {
		return 0, 0, false
	}
	rem := hi
	var q uint64
	for i := 0; i < 64; i++ {
		carry := rem >> 63
		rem = (rem << 1) | (lo >> 63)
		lo <<= 1
		q <<= 1
		if carry != 0 || rem >= d {
			rem -= d
			q |= 1
		}
	}
	return q, rem, true
}

func ensureTickTable() {
	if tickTabReady {
		return
	}
	// Compute target = floor(10000 * 2^126 / 10001) = 2^126 - ceil(2^126 / 10001).
	const d = uint64(10001)
	top := uint64(1) << 62
	qHi := top / d
	remHi := top % d
	qLo, rem, _ := div128(remHi, 0, d)
	if rem > 0 {
		qLo++
		if qLo == 0 {
			qHi++
		}
	}
	tLo := uint64(0) - qLo
	var borrow uint64
	if qLo > 0 {
		borrow = 1
	}
	tHi := top - qHi - borrow

	// Exact binary search for floor(sqrt(target)) in [0, 2^63].
	lo, hi := uint64(0), q63One
	for lo < hi {
		mid := lo + (hi-lo+1)/2
		mHi, mLo := mul64(mid, mid)
		if mHi < tHi || (mHi == tHi && mLo <= tLo) {
			lo = mid
		} else {
			hi = mid - 1
		}
	}
	tickPowQ63[0] = lo
	for i := 1; i < 20; i++ {
		tickPowQ63[i] = mulQ63(tickPowQ63[i-1], tickPowQ63[i-1])
	}
	tickTabReady = true
}

// SqrtNegRatioAtTickQ63 returns round(sqrt(1.0001^(-|tick|)) * 2^63).
func SqrtNegRatioAtTickQ63(tick int32) (uint64, error) {
	if tick < AbsoluteMinTick || tick > AbsoluteMaxTick {
		return 0, errors.New("tick out of full-range bounds")
	}
	ensureTickTable()

	absTick := uint32(tick)
	if tick < 0 {
		absTick = uint32(-tick)
	}
	ratio := q63One
	for i := uint(0); i < 20; i++ {
		if absTick&(1<<i) != 0 {
			ratio = mulQ63(ratio, tickPowQ63[i])
		}
	}
	return ratio, nil
}
