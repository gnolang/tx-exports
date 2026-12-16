// Package conviction implements a deterministic, zero-float, overflow-proof
// continuous conviction-voting, 2D risk-tiered + spend-proportional threshold,
// and pro-rata Minority Ragequit math engine for Gno.land.
//
// Key algorithmic properties:
//   - Fixed-point scale SCALE = 1_000_000_000 (1e9) with 128-bit intermediate
//     multiplication/division via math/bits (safe up to MaxInt64 ugnot).
//   - Normalized exponential capacitor recurrence:
//       C(h + dh) = alpha^dh * C(h) + (1 - alpha^dh) * S
//     evaluated in O(log dh) via binary exponentiation (PowScale), where
//     alpha = 2^(-1/HalfLifeBlocks) is derived purely in integer arithmetic.
//   - 2D Risk-Tiered + Quadratic Spend-Proportional Threshold T(r, kappa):
//       EditorialFloor = 500 bps (5%), ExecutableFloor = 1500 bps (15%),
//       plus quadratic barrier rho * u / (1 - u)^2 where u = r / beta_max.
//   - Open GovernedTarget interface enabling any external Gno realm to be
//     governed via Interrealm v2 cross(cur) dispatch.
package conviction

import (
	"math/bits"
)

const (
	// Scale is the 9-decimal fixed-point unit (1.0 == 1_000_000_000).
	Scale int64 = 1_000_000_000
	// BpsScale represents 100% in basis points.
	BpsScale int64 = 10_000
	// MaxInt64 is the maximum positive signed 64-bit integer.
	MaxInt64 int64 = 9_223_372_036_854_775_807

	// ln(2) * 1e9 = 693,147,181 (used for integer Taylor expansion of 2^(-1/H)).
	ln2Scaled int64 = 693_147_181

	// Default 2D risk-tier threshold floors (basis points of total shares).
	DefaultEditorialFloorBps  int64 = 500  // 5% floor for prose-only spec edits
	DefaultExecutableFloorBps int64 = 1500 // 15% floor for cross(cur) executable PRs
	DefaultSpendRhoBps        int64 = 800  // 8% quadratic spend-barrier coefficient
	DefaultBetaMaxBps         int64 = 2500 // 25% max single-proposal treasury spend
)

// RiskTier distinguishes prose-only specification patches from executable
// patches carrying a cross-realm ParamBinding action.
type RiskTier uint8

const (
	TierEditorial  RiskTier = 0
	TierExecutable RiskTier = 1
)

func (rt RiskTier) String() string {
	if rt == TierExecutable {
		return "EXECUTABLE"
	}
	return "EDITORIAL"
}

// Params holds immutable per-Charter conviction and threshold parameters.
type Params struct {
	HalfLifeBlocks     int64 // Blocks for conviction to close 50% of gap toward stake
	Alpha              int64 // Precomputed 2^(-1/HalfLifeBlocks) * Scale
	TimelockBlocks     int64 // Serial Minority Ragequit Timelock duration in blocks
	BetaMaxBps         int64 // Max single-PR spend fraction of GovernanceTreasury (1..9999)
	EditorialFloorBps  int64 // Minimum conviction fraction for TierEditorial PRs (default 500)
	ExecutableFloorBps int64 // Minimum conviction fraction for TierExecutable PRs (default 1500)
	SpendRhoBps        int64 // Quadratic spend barrier weight (default 800)
}

// GovernedTarget is an open cross-realm interface implemented by external
// Gno.land realms whose live parameters are governed by conviction-ratified
// specifications via Interrealm v2 cross(cur) dispatch.
type GovernedTarget interface {
	TargetPkgPath() string
	GetGovernedParam(paramKey string) (string, bool)
	ApplyGovernedParam(cur realm, charterID, specID, prID, specVersion int64, paramKey, expectedOldVal, newVal string)
}

// NewParams validates and builds a Params struct, deriving Alpha purely in
// integer fixed-point arithmetic from halfLifeBlocks.
func NewParams(halfLifeBlocks, timelockBlocks, betaMaxBps, editorialFloorBps, executableFloorBps, spendRhoBps int64) Params {
	if halfLifeBlocks < 1 {
		panic("conviction: halfLifeBlocks must be >= 1")
	}
	if timelockBlocks < 1 {
		panic("conviction: timelockBlocks must be >= 1")
	}
	if betaMaxBps <= 0 || betaMaxBps >= BpsScale {
		panic("conviction: betaMaxBps must be in (0, 10000)")
	}
	if editorialFloorBps <= 0 || editorialFloorBps >= BpsScale {
		panic("conviction: editorialFloorBps must be in (0, 10000)")
	}
	if executableFloorBps < editorialFloorBps || executableFloorBps >= BpsScale {
		panic("conviction: executableFloorBps must be in [editorialFloorBps, 10000)")
	}
	if spendRhoBps <= 0 || spendRhoBps >= BpsScale {
		panic("conviction: spendRhoBps must be in (0, 10000)")
	}
	return Params{
		HalfLifeBlocks:     halfLifeBlocks,
		Alpha:              AlphaFromHalfLife(halfLifeBlocks),
		TimelockBlocks:     timelockBlocks,
		BetaMaxBps:         betaMaxBps,
		EditorialFloorBps:  editorialFloorBps,
		ExecutableFloorBps: executableFloorBps,
		SpendRhoBps:        spendRhoBps,
	}
}

// DefaultCoreParams returns institutional cadence parameters for onyx-core.
func DefaultCoreParams() Params {
	return NewParams(
		200, // ~16 min half-life on onyx-1
		60,  // ~5 min Ragequit timelock
		DefaultBetaMaxBps,
		DefaultEditorialFloorBps,
		DefaultExecutableFloorBps,
		DefaultSpendRhoBps,
	)
}

// FastSandboxParams returns rapid real-block parameters for tavern-sandbox
// so judges can execute conviction crossing, Ragequit, and cross(cur) merge
// in ~25 seconds of live onyx-1 blocks.
func FastSandboxParams() Params {
	return NewParams(
		8,    // 8-block half-life
		6,    // 6-block Ragequit timelock
		4000, // 40% max single-PR spend cap in sandbox
		DefaultEditorialFloorBps,
		DefaultExecutableFloorBps,
		DefaultSpendRhoBps,
	)
}

// MulDiv computes floor((a * b) / den) using 128-bit intermediate arithmetic
// without floating point or 64-bit overflow.
func MulDiv(a, b, den int64) (int64, bool) {
	if a < 0 || b < 0 || den <= 0 {
		return 0, false
	}
	if a == 0 || b == 0 {
		return 0, true
	}
	hi, lo := bits.Mul64(uint64(a), uint64(b))
	d := uint64(den)
	if hi >= d {
		return 0, false
	}
	q, _ := bits.Div64(hi, lo, d)
	if q > uint64(MaxInt64) {
		return 0, false
	}
	return int64(q), true
}

// MulDivCeil computes ceil((a * b) / den) using 128-bit intermediate arithmetic.
func MulDivCeil(a, b, den int64) (int64, bool) {
	if a < 0 || b < 0 || den <= 0 {
		return 0, false
	}
	if a == 0 || b == 0 {
		return 0, true
	}
	hi, lo := bits.Mul64(uint64(a), uint64(b))
	d := uint64(den)
	if hi >= d {
		return 0, false
	}
	q, rem := bits.Div64(hi, lo, d)
	if rem > 0 {
		if q >= uint64(MaxInt64) {
			return 0, false
		}
		q++
	}
	if q > uint64(MaxInt64) {
		return 0, false
	}
	return int64(q), true
}

// MulScale computes floor((x * f) / Scale) with zero 64-bit overflow for all
// 0 <= x <= MaxInt64 and 0 <= f <= Scale.
func MulScale(x, f int64) int64 {
	if x <= 0 || f <= 0 {
		return 0
	}
	if f == Scale {
		return x
	}
	hi, lo := bits.Mul64(uint64(x), uint64(f))
	q, _ := bits.Div64(hi, lo, uint64(Scale))
	if q > uint64(MaxInt64) {
		return MaxInt64
	}
	return int64(q)
}

// AlphaFromHalfLife computes alpha = round(2^(-1/halfLife) * Scale) in pure
// integer arithmetic using the alternating Taylor series of exp(-ln(2)/H).
// Converges to 1e-9 accuracy in <= 14 integer terms for all halfLife >= 1.
func AlphaFromHalfLife(halfLife int64) int64 {
	if halfLife <= 1 {
		return Scale / 2 // exact 0.5
	}
	// x = ln(2) / H scaled by 1e9; since H >= 2, x <= 0.346573590.
	x := ln2Scaled / halfLife
	if x == 0 {
		// Extremely large half-life: alpha is 1 - 1e-9 (smallest non-unit decay).
		return Scale - 1
	}

	// Alternating series: sum_{k=0}^{14} (-1)^k * x^k / k!
	sum := Scale
	term := Scale
	for k := int64(1); k <= 14; k++ {
		term = MulScale(term, x) / k
		if term == 0 {
			break
		}
		if k%2 == 1 {
			sum -= term
		} else {
			sum += term
		}
	}
	if sum <= 0 {
		return 1
	}
	if sum >= Scale {
		return Scale - 1
	}
	return sum
}

// PowScale computes floor(alpha^exp) in Scale units via O(log exp) binary
// exponentiation. Safe for arbitrary exp up to 10^12 with early zero exit.
func PowScale(alpha, exp int64) int64 {
	if exp <= 0 {
		return Scale
	}
	if alpha <= 0 {
		return 0
	}
	if alpha >= Scale {
		return Scale
	}
	result := Scale
	base := alpha
	e := exp
	for e > 0 {
		if e&1 == 1 {
			result = MulScale(result, base)
			if result == 0 {
				return 0
			}
		}
		e >>= 1
		if e > 0 {
			base = MulScale(base, base)
			if base == 0 {
				return 0
			}
		}
	}
	return result
}

// ComputeConviction evaluates the exact continuous-block conviction at
// h = lastHeight + deltaBlocks in O(log deltaBlocks):
//
//	C(h) = alpha^dh * lastC + (1 - alpha^dh) * stake
//
// Invariant: C(h) is bounded in [min(lastC, stake), max(lastC, stake)] and
// never overflows int64 even for MaxInt64 stake and deltaBlocks = 10^9.
func ComputeConviction(p Params, lastC, stake, deltaBlocks int64) int64 {
	if lastC < 0 {
		lastC = 0
	}
	if stake < 0 {
		stake = 0
	}
	if deltaBlocks <= 0 {
		return lastC
	}
	alpha := p.Alpha
	if alpha <= 0 {
		alpha = AlphaFromHalfLife(p.HalfLifeBlocks)
	}
	alphaPow := PowScale(alpha, deltaBlocks)
	decayed := MulScale(lastC, alphaPow)
	charged := MulScale(stake, Scale-alphaPow)
	return decayed + charged
}

// ThresholdResult captures the 2D risk-tiered + spend-proportional threshold
// evaluation for both governance enforcement and UI/gnoweb telemetry.
type ThresholdResult struct {
	Threshold       int64 // Required conviction in share units
	RequiredBps     int64 // Required conviction as bps of totalShares (may exceed 10000 if unpassable)
	SpendRatioBps   int64 // RequestedUgnot / TreasuryUgnot in bps
	WithinSpendCap  bool  // True iff RequestedUgnot / TreasuryUgnot <= BetaMaxBps
	Passable        bool  // True iff WithinSpendCap && Threshold <= totalShares && totalShares > 0
}

// ComputeThreshold evaluates the 2D risk-tiered + spend-proportional quadratic
// threshold T(r, kappa):
//
//	u = r / beta_max  in [0, 1)
//	ReqFrac(r, kappa) = floor_kappa + rho * u / (1 - u)^2
//	T(r, kappa) = ceil(ReqFrac * totalShares)
//
// Guarantees:
//   - Non-zero floor: TierEditorial >= 500 bps (5%), TierExecutable >= 1500 bps (15%).
//   - Spend exceeding BetaMaxBps returns WithinSpendCap=false, Passable=false.
//   - Near-cap spend causes ReqFrac to rise quadratically past 100% (Passable=false).
func ComputeThreshold(p Params, tier RiskTier, requestedUgnot, treasuryUgnot, totalShares int64) ThresholdResult {
	res := ThresholdResult{}
	if totalShares <= 0 {
		return res
	}
	if requestedUgnot < 0 {
		return res
	}

	floorBps := p.EditorialFloorBps
	if tier == TierExecutable {
		floorBps = p.ExecutableFloorBps
	}

	if requestedUgnot == 0 {
		th, ok := MulDivCeil(totalShares, floorBps, BpsScale)
		if !ok || th < 1 {
			th = 1
		}
		res.Threshold = th
		res.RequiredBps = floorBps
		res.SpendRatioBps = 0
		res.WithinSpendCap = true
		res.Passable = th <= totalShares
		return res
	}

	// Non-zero spend requires positive treasury and strict compliance with BetaMaxBps.
	if treasuryUgnot <= 0 {
		res.Threshold = MaxInt64 / 2
		res.RequiredBps = BpsScale * 10
		return res
	}

	// Exact integer check: requestedUgnot * BpsScale <= treasuryUgnot * BetaMaxBps
	// Use 128-bit comparison to avoid overflow on large ugnot treasuries.
	lhsHi, lhsLo := bits.Mul64(uint64(requestedUgnot), uint64(BpsScale))
	rhsHi, rhsLo := bits.Mul64(uint64(treasuryUgnot), uint64(p.BetaMaxBps))

	spendBps, okSpend := MulDivCeil(requestedUgnot, BpsScale, treasuryUgnot)
	if !okSpend {
		spendBps = BpsScale
	}
	res.SpendRatioBps = spendBps

	if lhsHi > rhsHi || (lhsHi == rhsHi && lhsLo >= rhsLo) {
		// r >= beta_max: strictly unexecutable (even exact equality hits 1/(beta-r)^2 asymptote).
		res.Threshold = MaxInt64 / 2
		res.RequiredBps = BpsScale * 10
		res.WithinSpendCap = false
		res.Passable = false
		return res
	}

	res.WithinSpendCap = true

	// Compute u = (requestedUgnot * BpsScale) / (treasuryUgnot * BetaMaxBps) scaled by Scale.
	// Since lhs < rhs, uScale is strictly in [0, Scale - 1].
	// Use exact denominator den = treasuryUgnot * BetaMaxBps via scaled division:
	// rScale = (requestedUgnot * Scale) / treasuryUgnot
	// betaScale = BetaMaxBps * (Scale / BpsScale) = BetaMaxBps * 100_000
	rScale, okR := MulDivCeil(requestedUgnot, Scale, treasuryUgnot)
	betaScale := p.BetaMaxBps * (Scale / BpsScale)
	if !okR || rScale >= betaScale {
		res.Threshold = MaxInt64 / 2
		res.RequiredBps = BpsScale * 10
		res.WithinSpendCap = false
		res.Passable = false
		return res
	}

	uScale, okU := MulDivCeil(rScale, Scale, betaScale)
	if !okU || uScale >= Scale {
		res.Threshold = MaxInt64 / 2
		res.RequiredBps = BpsScale * 10
		res.Passable = false
		return res
	}

	oneMinusU := Scale - uScale
	// denomSq = (1 - u)^2 in Scale units (floor to be conservative -> higher threshold).
	denomSq := MulScale(oneMinusU, oneMinusU)
	if denomSq <= 0 {
		res.Threshold = MaxInt64 / 2
		res.RequiredBps = BpsScale * 10
		res.Passable = false
		return res
	}

	// spendAddScale = rhoScale * uScale / denomSq
	rhoScale := p.SpendRhoBps * (Scale / BpsScale)
	numScale := MulScale(rhoScale, uScale)
	spendAddScale, okAdd := MulDivCeil(numScale, Scale, denomSq)
	if !okAdd {
		res.Threshold = MaxInt64 / 2
		res.RequiredBps = BpsScale * 10
		res.Passable = false
		return res
	}

	floorScale := floorBps * (Scale / BpsScale)
	totalFracScale := floorScale + spendAddScale
	if totalFracScale < floorScale {
		totalFracScale = MaxInt64 / 2
	}

	reqBps, okBps := MulDivCeil(totalFracScale, BpsScale, Scale)
	if !okBps {
		reqBps = BpsScale * 10
	}
	res.RequiredBps = reqBps

	th, okTh := MulDivCeil(totalShares, totalFracScale, Scale)
	if !okTh {
		res.Threshold = MaxInt64 / 2
		res.Passable = false
		return res
	}
	if th < 1 {
		th = 1
	}
	res.Threshold = th
	res.Passable = th <= totalShares
	return res
}

// ComputeRagequitPayout calculates the exact pro-rata ugnot payout for burning
// burnShares out of totalShares against 100% of the Charter's un-executed
// governanceTreasuryUgnot. Floor-rounded to guarantee treasury solvency.
func ComputeRagequitPayout(burnShares, totalShares, governanceTreasuryUgnot int64) (int64, bool) {
	if burnShares <= 0 || totalShares <= 0 || burnShares > totalShares || governanceTreasuryUgnot < 0 {
		return 0, false
	}
	return MulDiv(burnShares, governanceTreasuryUgnot, totalShares)
}

// BlocksToThreshold estimates the exact minimum blocks deltaH >= 0 needed for
// conviction to reach threshold given constant stake, using O(log maxBlocks)
// binary search. Returns (0, true) if already met; (-1, false) if unreachable
// (e.g., stake < threshold).
func BlocksToThreshold(p Params, currentC, stake, threshold int64) (int64, bool) {
	if threshold <= 0 {
		return 0, true
	}
	if currentC >= threshold {
		return 0, true
	}
	if stake < threshold {
		return -1, false
	}
	// Since C(h) approaches stake asymptotically, if stake == threshold it can
	// only reach threshold once alpha^dh rounds to 0; search up to 64*HalfLife.
	hi := p.HalfLifeBlocks * 64
	if hi < 1024 {
		hi = 1024
	}
	if hi > 10_000_000 {
		hi = 10_000_000
	}
	if ComputeConviction(p, currentC, stake, hi) < threshold {
		return -1, false
	}
	lo := int64(0)
	for lo < hi {
		mid := lo + (hi-lo)/2
		if ComputeConviction(p, currentC, stake, mid) >= threshold {
			hi = mid
		} else {
			lo = mid + 1
		}
	}
	return lo, true
}
