// Package feehook is the dynamic fee policy of the Gaze AMM.
//
// The Solidity source implements this policy as an IZAMMHook contract that is
// called before and after every swap. Gno realms cannot make arbitrary
// callbacks into each other, so the same policy is evaluated inside the pool
// realm from a configuration object plus the market state that the market realm
// pushes into the pool. The economic model is unchanged: bootstrap decay, skew
// protection, asymmetric imbalance fee, price impact limit, volatility fee, and
// the four close window modes.
//
// Derived from z-fi/pm (https://github.com/z-fi/pm), Copyright (c) 2026 zOrg,
// used under the MIT License; the notice is in NOTICE.md in this package.
// The economic design is theirs; the Gno adaptation is described in
// docs/PORTING.md. See README.md for the credit.
package feehook

import (
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/math"
	"gno.land/p/onbloc/uint256/v0"
)

// Configuration flag bits, identical to the Solidity constants.
const (
	FlagSkew        int64 = 0x01
	FlagBootstrap   int64 = 0x02
	FlagAsymmetric  int64 = 0x10
	FlagPriceImpact int64 = 0x20
	FlagVolatility  int64 = 0x40

	// FlagNeedsReserves marks the policy bits whose fee depends on pool reserves.
	FlagNeedsReserves int64 = FlagSkew | FlagAsymmetric

	// Close window modes, encoded in bits 2 to 3 of Flags.
	CloseModeHalt    int64 = 0
	CloseModeFixed   int64 = 1
	CloseModeMinFee  int64 = 2
	CloseModeDynamic int64 = 3

	// Halted is the sentinel the policy returns when trading must stop.
	Halted int64 = math.BPS + 1

	// SnapshotCount is the size of the volatility circular buffer.
	SnapshotCount = 10
)

// Config mirrors the packed Solidity Config struct. Every fee is in basis
// points and every window is in seconds.
type Config struct {
	MinFeeBps          int64
	MaxFeeBps          int64
	MaxSkewFeeBps      int64
	FeeCapBps          int64
	SkewRefBps         int64
	AsymmetricFeeBps   int64
	CloseWindow        int64
	CloseWindowFeeBps  int64
	MaxPriceImpactBps  int64
	BootstrapWindow    int64
	VolatilityFeeBps   int64
	VolatilityWindow   int64
	Flags              int64
	ExtraFlags         int64
}

// DefaultConfig reproduces the constructor defaults of PMFeeHook.
func DefaultConfig() Config {
	return Config{
		MinFeeBps:         10,
		MaxFeeBps:         75,
		MaxSkewFeeBps:     80,
		FeeCapBps:         300,
		SkewRefBps:        4000,
		AsymmetricFeeBps:  20,
		CloseWindow:       3600,
		CloseWindowFeeBps: 40,
		MaxPriceImpactBps: 1200,
		BootstrapWindow:   172800,
		VolatilityFeeBps:  0,
		VolatilityWindow:  0,
		// skew, bootstrap, close mode 1, asymmetric, price impact
		Flags:      FlagSkew | FlagBootstrap | (CloseModeFixed << 2) | FlagAsymmetric | FlagPriceImpact,
		ExtraFlags: 0x01,
	}
}

// MarketState is the subset of market lifecycle data the policy needs. The
// market realm pushes these values into the pool registry when a market is
// created, closed, or resolved.
type MarketState struct {
	Resolved bool
	Close    int64
}

// CloseWindowMode extracts the close window mode from the flags.
func (c Config) CloseWindowMode() int64 {
	return (c.Flags >> 2) & 0x03
}

// SkewCurveExponent extracts the skew curve exponent from extraFlags.
func (c Config) SkewCurveExponent() int64 {
	return c.ExtraFlags & 0x03
}

// BootstrapDecayMode extracts the bootstrap decay mode from extraFlags.
func (c Config) BootstrapDecayMode() int64 {
	return (c.ExtraFlags >> 2) & 0x03
}

// Enabled reports whether a policy bit is set.
func (c Config) Enabled(flag int64) bool {
	return c.Flags&flag != 0
}

// InCloseWindow reports whether now is inside the configured close window.
func (c Config) InCloseWindow(m MarketState, now int64) bool {
	return c.CloseWindow != 0 && m.Close > 0 && now+c.CloseWindow >= m.Close
}

// EnforceOpen returns Halted when a swap must be rejected for reasons that do
// not depend on the fee: the market is resolved, the close time passed, or the
// close window is in halt mode.
func EnforceOpen(c Config, m MarketState, now int64) int64 {
	if m.Resolved || (m.Close != 0 && now >= m.Close) {
		return Halted
	}
	if c.CloseWindowMode() == CloseModeHalt && c.CloseWindow != 0 && m.Close > 0 &&
		now+c.CloseWindow >= m.Close {
		return Halted
	}
	return 0
}

// BootstrapFee returns the time decaying launch fee. Mode 0 is linear, mode 1
// is cubic, mode 2 is square root, and mode 3 is ease in.
func BootstrapFee(start, now int64, c Config) int64 {
	if c.BootstrapWindow == 0 {
		return c.MinFeeBps
	}
	if now <= start {
		return c.MaxFeeBps
	}
	elapsed := now - start
	if elapsed >= c.BootstrapWindow {
		return c.MinFeeBps
	}
	revenueRange := c.MaxFeeBps - c.MinFeeBps
	progressBps := (elapsed * math.BPS) / c.BootstrapWindow
	mode := c.BootstrapDecayMode()
	var ratio int64
	switch mode {
	case 0:
		ratio = progressBps
	case 1:
		r := math.BPS - progressBps
		ratio = math.BPS - (r*r*r)/math.BPSSquared
	case 2:
		ratio = math.ToInt64(math.Sqrt(math.I64(progressBps * math.BPS)))
	default:
		ratio = math.BPS - math.ToInt64(math.Sqrt(math.I64((math.BPS - progressBps) * math.BPS)))
	}
	return c.MaxFeeBps - (revenueRange*ratio)/math.BPS
}

// SkewFee penalizes pools whose probability is far from even. The curve is
// linear, quadratic, cubic, or quartic according to extraFlags.
func SkewFee(yesIsToken0 bool, c Config, r0, r1 *uint256.Uint) int64 {
	yesReserve, noReserve := Reserves(yesIsToken0, r0, r1)
	pBps := ProbabilityBps(yesReserve, noReserve)
	skew := pBps - 5000
	if skew < 0 {
		skew = -skew
	}
	if c.SkewRefBps == 0 || skew >= c.SkewRefBps {
		return c.MaxSkewFeeBps
	}
	ratio := (skew * math.BPS) / c.SkewRefBps
	// Each power is at most 10^16 and fits in int64. Multiplying the fourth
	// power by a basis-point fee can exceed int64, so widen that step before
	// dividing once (preserving the curve's rounding).
	numerator, denominator := ratio, math.BPS
	exponent := c.SkewCurveExponent()
	for power := int64(0); power < exponent; power++ {
		numerator *= ratio
		denominator *= math.BPS
	}
	return math.ToInt64(math.MulDiv(math.I64(c.MaxSkewFeeBps), math.I64(numerator), math.I64(denominator)))
}

// AsymmetricFee is the linear imbalance component that complements the skew
// curve.
func AsymmetricFee(yesIsToken0 bool, c Config, r0, r1 *uint256.Uint) int64 {
	yesReserve, noReserve := Reserves(yesIsToken0, r0, r1)
	pBps := ProbabilityBps(yesReserve, noReserve)
	deviation := pBps - 5000
	if deviation < 0 {
		deviation = -deviation
	}
	return (c.AsymmetricFeeBps * deviation) / 5000
}

// Snapshot is one recorded probability observation.
type Snapshot struct {
	Timestamp int64
	PriceBps  int64
}

// History is the circular buffer of recent probabilities together with the
// block height guard that limits recording to once per block.
type History struct {
	Slots     [SnapshotCount]Snapshot
	Index     int
	LastBlock int64
}

// Record stores a probability snapshot once per block.
func (h *History) Record(now, block, priceBps int64) {
	if now < 0 {
		return
	}
	if h.LastBlock == block && block != 0 {
		return
	}
	h.Slots[h.Index] = Snapshot{Timestamp: now, PriceBps: priceBps}
	if h.Index == SnapshotCount-1 {
		h.Index = 0
	} else {
		h.Index++
	}
	h.LastBlock = block
}

// VolatilityFee charges an extra fee when recent probabilities disagree. It
// returns zero until at least three snapshots exist.
func VolatilityFee(h *History, now int64, c Config) int64 {
	cutoff := int64(0)
	if c.VolatilityWindow != 0 && c.VolatilityWindow < now {
		cutoff = now - c.VolatilityWindow
	}
	count := int64(0)
	sum := int64(0)
	sumSq := int64(0)
	for i := 0; i < SnapshotCount; i++ {
		s := h.Slots[i]
		if s.Timestamp == 0 {
			continue
		}
		if cutoff != 0 && s.Timestamp < cutoff {
			continue
		}
		sum += s.PriceBps
		sumSq += s.PriceBps * s.PriceBps
		count++
	}
	if count < 3 {
		return 0
	}
	mean := sum / count
	if mean == 0 {
		return 0
	}
	varianceSum := sumSq - 2*mean*sum + count*mean*mean
	if varianceSum < 0 {
		varianceSum = 0
	}
	variance := varianceSum / count
	volatilityPct := (math.ToInt64(math.Sqrt(math.I64(variance))) * 100) / mean
	if volatilityPct >= 10 {
		return c.VolatilityFeeBps
	}
	if volatilityPct <= 2 {
		return 0
	}
	return (c.VolatilityFeeBps * (volatilityPct - 2)) / 8
}

// ComputeFee returns the fee in basis points for a swap, or Halted.
func ComputeFee(c Config, meta Meta, m MarketState, r0, r1 *uint256.Uint, h *History, now int64) int64 {
	if !meta.Active {
		return Halted
	}
	if halt := EnforceOpen(c, m, now); halt != 0 {
		return halt
	}
	if c.InCloseWindow(m, now) {
		switch c.CloseWindowMode() {
		case CloseModeFixed:
			return math.MinInt64(c.CloseWindowFeeBps, c.FeeCapBps)
		case CloseModeMinFee:
			return c.MinFeeBps
		}
		// Dynamic mode falls through to the full computation.
	}
	total := c.MinFeeBps
	if c.Enabled(FlagBootstrap) {
		total = BootstrapFee(meta.Start, now, c)
	}
	if c.Enabled(FlagSkew) {
		total += SkewFee(meta.YesIsToken0, c, r0, r1)
	}
	if c.Enabled(FlagAsymmetric) {
		total += AsymmetricFee(meta.YesIsToken0, c, r0, r1)
	}
	if c.Enabled(FlagVolatility) && h != nil {
		total += VolatilityFee(h, now, c)
	}
	if total > c.FeeCapBps {
		return c.FeeCapBps
	}
	return total
}

// Meta is the per pool registration record the policy needs.
type Meta struct {
	Start      int64
	Active     bool
	YesIsToken0 bool
}

// Reserves maps pool reserves to YES and NO reserves.
func Reserves(yesIsToken0 bool, r0, r1 *uint256.Uint) (*uint256.Uint, *uint256.Uint) {
	if yesIsToken0 {
		return r0, r1
	}
	return r1, r0
}

// ProbabilityBps returns P(YES) in basis points, defined as the NO reserve
// share of the pool.
func ProbabilityBps(yesReserve, noReserve *uint256.Uint) int64 {
	total := math.Add(yesReserve, noReserve)
	if total.IsZero() {
		return 5000
	}
	return math.ToInt64(math.MulDiv(noReserve, math.I64(math.BPS), total))
}

// PriceImpactBps returns the absolute probability change between two reserve
// states, in basis points.
func PriceImpactBps(yesIsToken0 bool, r0Before, r1Before, r0After, r1After *uint256.Uint) int64 {
	if r0Before.IsZero() || r1Before.IsZero() || r0After.IsZero() || r1After.IsZero() {
		return 0
	}
	yesBefore, noBefore := Reserves(yesIsToken0, r0Before, r1Before)
	yesAfter, noAfter := Reserves(yesIsToken0, r0After, r1After)
	pBefore := ProbabilityBps(yesBefore, noBefore)
	pAfter := ProbabilityBps(yesAfter, noAfter)
	if pAfter > pBefore {
		return pAfter - pBefore
	}
	return pBefore - pAfter
}

// AmountOutExactIn quotes a constant product swap with the supplied fee.
func AmountOutExactIn(amountIn, rIn, rOut *uint256.Uint, feeBps int64) *uint256.Uint {
	if amountIn.IsZero() || rIn.IsZero() || rOut.IsZero() || feeBps >= math.BPS {
		return uint256.Zero()
	}
	inWithFee := math.MulDiv(amountIn, math.I64(math.BPS-feeBps), math.I64(math.BPS))
	numerator := math.Mul(inWithFee, rOut)
	denominator := math.Add(rIn, inWithFee)
	return math.Div(numerator, denominator)
}
