package lendmath

// This file is the interest engine: the utilization reading, the borrow-rate
// curve, per-block integer accrual, and the saver/protocol split. All of it
// is ledger O27, owner-approved 2026-11-30, and all of it is labeled exactly
// as O27 demands wherever a user could read it as a promise: DEMO
// PARAMETERS, NOT A PROMISE OF RETURNS.
//
// The curve: borrow APR rises linearly from 10% at 0% utilization to 100% at
// 100% utilization. Linear, not the kinked Aave-style curve, because a kink
// needs a second set of parameters to tune and defend, and a testnet bank
// with three users does not need one. The economic point survives either
// shape: borrowing costs more when the pool is busy, which is what pushes
// utilization back down.
//
// THE BLOCK-YEAR CONVERSION. Onyx targets ~6s blocks, so one year is
// 365*24*3600/6 = 5,256,000 blocks. APR-to-per-block is linear division
// (simple interest, no per-block compounding): rate_ppb = APR_ppm * 1000 /
// blocks_per_year. At the curve's ends that gives 19 and 190 parts-per-
// billion per block, the anchors O27 was approved against. The floor means
// the realized APR is a hair under nominal (at most ~0.53 percentage points
// at the 190 end): rate rounding goes to the BORROWER, never against them.
//
// Accrual is chunked: the realm must call AccrueInterest with at most
// MaxAccrualBlocks elapsed blocks per call and loop over longer gaps, the
// same discipline ale_lend uses (accrueChunk = 10000). The chunk cap is what
// keeps the accrual product inside int64 - see the bound in AccrueInterest.

const (
	// RateScale is the denominator for per-block interest rates: a rate of
	// 19 means 19 parts per billion of the outstanding debt per block.
	RateScale = int64(1000000000)

	// BlocksPerYear is the Onyx block-year at the ~6s target block time.
	BlocksPerYear = int64(5256000)

	// MinBorrowAPRPPM is the curve's floor: 10% APR at zero utilization.
	MinBorrowAPRPPM = int64(100000)

	// MaxBorrowAPRPPM is the curve's ceiling: 100% APR at full utilization.
	MaxBorrowAPRPPM = int64(1000000)

	// MaxRatePerBlock is a sanity ceiling on any rate handed to
	// AccrueInterest, ~5x above the curve's true maximum of 190. It is NOT
	// derived from the curve on purpose: if a curve constant were ever
	// wrong, this independent bound still caps the damage, and it is the
	// number the accrual overflow proof is written against.
	MaxRatePerBlock = int64(1000)

	// MaxAccrualBlocks is the largest elapsed-block span one AccrueInterest
	// call may cover (~16.7 hours at 6s blocks). Longer gaps must be
	// chunked by the caller.
	MaxAccrualBlocks = int64(10000)

	// ProtocolCutBps is the protocol reserve's share of accrued interest:
	// 10%. Savers receive the rest (90%) via SplitInterest.
	ProtocolCutBps = int64(1000)
)

// UtilizationPPM returns borrowed/supplied in parts per million, capped at
// 100%. A pool with nothing supplied reads 0% - an empty pool has no market
// to price. The cap is a belt over an invariant (the bank can never lend
// more WUSD than exists, so borrowed <= supplied always holds); if that
// invariant were ever broken by a bug, the rate stays bounded instead of
// exploding.
//
// Overflow: borrowed * PpmScale <= 2e9 * 1e6 = 2e15.
func UtilizationPPM(borrowedMicroWUSD, suppliedMicroWUSD int64) int64 {
	MustValidTotal(borrowedMicroWUSD)
	MustValidTotal(suppliedMicroWUSD)
	if suppliedMicroWUSD == 0 {
		return 0
	}
	u := borrowedMicroWUSD * PpmScale / suppliedMicroWUSD
	if u > PpmScale {
		return PpmScale
	}
	return u
}

// BorrowAPRPPM evaluates the O27 rate curve: 10% APR at 0% utilization,
// 100% at full utilization, linear between, in parts per million.
//
// Overflow: u * (Max-Min) <= 1e6 * 900000 = 9e11.
func BorrowAPRPPM(utilizationPPM int64) int64 {
	if utilizationPPM < 0 || utilizationPPM > PpmScale {
		panic("lendmath: utilization must be within [0, PpmScale]")
	}
	span := (MaxBorrowAPRPPM - MinBorrowAPRPPM) * utilizationPPM / PpmScale
	return MinBorrowAPRPPM + span
}

// BorrowRatePerBlock converts the curve's APR at the given utilization into
// a per-block rate on RateScale (parts per billion), floored.
//
// The two anchors O27 was approved against, computed by hand:
//
//	u = 0    -> APR 100000 ppm  -> 100000*1000/5256000 = 19.02  -> 19
//	u = 1e6  -> APR 1000000 ppm -> 1e9/5256000        = 190.26 -> 190
//
// The order of operations is exact-safe: RateScale/PpmScale = 1000 divides
// evenly, so apr*1000 is computed first (<= 1e9) and only one floor happens.
func BorrowRatePerBlock(utilizationPPM int64) int64 {
	return BorrowAPRPPM(utilizationPPM) * (RateScale / PpmScale) / BlocksPerYear
}

// AccrueInterest returns the simple interest on a debt over elapsed blocks
// at a per-block rate on RateScale:
//
//	interest = debt * rate * blocks / RateScale      (real-number view)
//
// computed as a split product so it cannot overflow:
//
//	q, r = debt/RateScale, debt%RateScale
//	interest = q*rate*blocks + r*rate*blocks/RateScale
//
// with debt <= 2e9 giving q <= 2, and the bounds rate <= MaxRatePerBlock
// (1000) and blocks <= MaxAccrualBlocks (10000) making the worst term
// r*rate*blocks < 1e9 * 1000 * 10000 = 1e16, inside int64. THIS is why the
// rate and chunk caps exist: they are load-bearing in the overflow proof,
// not decoration.
//
// Rounding is floor, per chunk. Two consequences, both acceptable and both
// bounded:
//
//   - Chunked accrual loses up to (chunks-1) units versus one big span.
//     At the 10000-block chunk this is sub-cent dust on any real position.
//   - A dust debt (a few micro-WUSD) accrues zero for a while, then steps.
//     The lost interest is bounded by 1 unit per chunk and always goes in
//     the BORROWER's favor. The bank never over-charges to compensate for
//     rounding.
//
// Panics on a negative rate, a rate above MaxRatePerBlock, or an elapsed
// span outside [0, MaxAccrualBlocks] - the realm must chunk longer gaps.
func AccrueInterest(debtMicroWUSD, ratePerBlock, elapsedBlocks int64) int64 {
	MustValidTotal(debtMicroWUSD)
	if ratePerBlock < 0 || ratePerBlock > MaxRatePerBlock {
		panic("lendmath: rate must be within [0, MaxRatePerBlock]")
	}
	if elapsedBlocks < 0 || elapsedBlocks > MaxAccrualBlocks {
		panic("lendmath: elapsedBlocks must be within [0, MaxAccrualBlocks]")
	}
	q := debtMicroWUSD / RateScale
	r := debtMicroWUSD % RateScale
	return q*ratePerBlock*elapsedBlocks + r*ratePerBlock*elapsedBlocks/RateScale
}

// SplitInterest divides accrued interest into the savers' cut (90%, credited
// into the pool and picked up by the share price) and the protocol reserve
// (10%), such that the two always sum EXACTLY to total - not one unit is
// created or lost.
//
// The floor is applied to the protocol's cut and the savers receive the
// remainder, so rounding favors the savers by under one unit per split.
// Same theme as every rounding rule in this package: floors land in favor
// of the party the bank owes money to, never in favor of the house.
//
// Overflow: total * ProtocolCutBps <= 2e9 * 1000 = 2e12.
func SplitInterest(totalMicroWUSD int64) (savers, protocol int64) {
	MustValidTotal(totalMicroWUSD)
	protocol = totalMicroWUSD * ProtocolCutBps / BpsScale
	savers = totalMicroWUSD - protocol
	return savers, protocol
}
