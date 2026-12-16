package math

import "math/overflow"

const (
	// Ray is fixed-point precision for rate math (1e18).
	Ray int64 = 1_000_000_000_000_000_000

	// NanoRay is a smaller unit (1e9) used to avoid int64 overflow
	// when multiplying principal by per-block interest rates.
	NanoRay int64 = 1_000_000_000

	// BPDenom is the basis points denominator (10000 = 100%).
	BPDenom int64 = 10_000

	// DefaultBlocksPerYear assumes ~12s blocks (~2,102,400 blocks/year).
	DefaultBlocksPerYear int64 = 2_102_400
)

// KinkModel is a utilization-based interest rate model with a kink.
// Below the kink utilization, the borrow rate rises linearly with utilization.
// Above the kink, a much steeper jump multiplier applies.
// All rates are expressed per block in NanoRay units.
type KinkModel struct {
	// BaseRateNano is the base borrow rate per block (NanoRay units).
	BaseRateNano int64
	// KinkUtilizationBP is the utilization at the kink in basis points (0-10000).
	KinkUtilizationBP int64
	// BaseMultiplierNano is the rate slope below the kink
	// (NanoRay per block per 100% utilization).
	BaseMultiplierNano int64
	// JumpMultiplierNano is the rate slope above the kink
	// (NanoRay per block per 100% utilization).
	JumpMultiplierNano int64
}

// NewKinkModel creates a KinkModel from annualized rates in basis points.
// blocksPerYear is the number of blocks per year (uses DefaultBlocksPerYear if 0).
//
// Example: 2% base APY, 80% kink, 10% slope APY, 100% jump APY:
//	model := NewKinkModel(200, 8000, 1000, 10000, 0)
func NewKinkModel(baseAPYBP, kinkUtilizationBP, slopeAPYBP, jumpAPYBP int64, blocksPerYear int64) KinkModel {
	if blocksPerYear == 0 {
		blocksPerYear = DefaultBlocksPerYear
	}
	toPerBlockNano := func(apyBP int64) int64 {
		// ratePerBlock = apyBP / 10000 * Ray / blocksPerYear
		// expressed in NanoRay: apyBP * NanoRay / (10000 * blocksPerYear)
		denom := BPDenom * blocksPerYear
		q := apyBP / denom
		r := apyBP % denom
		return q*NanoRay + overflow.Mul64p(r, NanoRay)/denom
	}
	return KinkModel{
		BaseRateNano:        toPerBlockNano(baseAPYBP),
		KinkUtilizationBP:   kinkUtilizationBP,
		BaseMultiplierNano:  toPerBlockNano(slopeAPYBP),
		JumpMultiplierNano:  toPerBlockNano(jumpAPYBP),
	}
}

// UtilizationBPS computes utilization in basis points: totalBorrow / totalSupply.
// Returns 0 if totalSupply is 0, BPDenom (100%) if borrow >= supply.
func UtilizationBPS(totalBorrow, totalSupply int64) int64 {
	if totalSupply == 0 {
		return 0
	}
	if totalBorrow >= totalSupply {
		return BPDenom
	}
	return overflow.Mul64p(totalBorrow, BPDenom) / totalSupply
}

// BorrowRateNano computes the borrow interest rate per block in NanoRay units.
func BorrowRateNano(model KinkModel, utilizationBP int64) int64 {
	if utilizationBP <= model.KinkUtilizationBP {
		if model.KinkUtilizationBP == 0 {
			return model.BaseRateNano
		}
		return model.BaseRateNano + overflow.Mul64p(model.BaseMultiplierNano, utilizationBP)/model.KinkUtilizationBP
	}
	above := utilizationBP - model.KinkUtilizationBP
	remaining := BPDenom - model.KinkUtilizationBP
	if remaining == 0 {
		return model.BaseRateNano + model.BaseMultiplierNano + model.JumpMultiplierNano
	}
	return model.BaseRateNano + model.BaseMultiplierNano + overflow.Mul64p(model.JumpMultiplierNano, above)/remaining
}

// SupplyRateNano computes the supply interest rate per block in NanoRay units.
// supplyRate = borrowRate * utilization * (1 - reserveFactor)
func SupplyRateNano(borrowRateNano, utilizationBP, reserveFactorBP int64) int64 {
	if borrowRateNano == 0 || utilizationBP == 0 {
		return 0
	}
	gross := overflow.Mul64p(borrowRateNano, utilizationBP) / BPDenom
	return overflow.Mul64p(gross, BPDenom-reserveFactorBP) / BPDenom
}

// InterestAccrued computes simple interest: principal * rateNano * blocks / NanoRay.
// Uses safe chunked multiplication to avoid int64 overflow.
// rateNano is the per-block interest rate in NanoRay units (1e9 = 100% per block).
func InterestAccrued(principal int64, rateNano int64, blocks int64) int64 {
	if principal == 0 || rateNano == 0 || blocks == 0 {
		return 0
	}
	q := principal / NanoRay
	r := principal % NanoRay
	interest := overflow.Mul64p(overflow.Mul64p(q, rateNano), blocks)
	interest += overflow.Mul64p(overflow.Mul64p(r, rateNano)/NanoRay, blocks)
	interest += overflow.Mul64p(overflow.Mul64p(r, rateNano)%NanoRay, blocks) / NanoRay
	return interest
}

// AccumulateIndex updates an interest index by accruing interest over blocks.
// The index represents a cumulative growth factor starting at Ray (= 1.0).
// Returns index + interest accrued on the index itself.
func AccumulateIndex(index int64, rateNano int64, blocks int64) int64 {
	if rateNano == 0 || blocks == 0 {
		return index
	}
	interest := InterestAccrued(index, rateNano, blocks)
	return index + interest
}

// MaxBorrowable computes the maximum borrow amount given collateral value and LTV.
// ltvBP is the loan-to-value ratio in basis points (e.g. 7000 = 70%).
func MaxBorrowable(collateralValue int64, ltvBP int64) int64 {
	if ltvBP <= 0 || ltvBP >= BPDenom {
		return 0
	}
	return overflow.Mul64p(collateralValue, ltvBP) / BPDenom
}
