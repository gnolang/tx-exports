package health

import "math/overflow"

const (
	// Ray is fixed-point precision (1e18).
	Ray int64 = 1_000_000_000_000_000_000

	// BPDenom is the basis points denominator (10000 = 100% = health factor of 1.0).
	BPDenom int64 = 10_000

	// MaxInt64 is the maximum int64 value, used for infinite health factor.
	MaxInt64 int64 = 9223372036854775807
)

// PositionSnapshot captures the on-chain values needed to evaluate a position.
// All value fields are in a common pricing unit (e.g. ugnot equivalent).
type PositionSnapshot struct {
	// CollateralValue is the market value of supplied collateral.
	CollateralValue int64
	// CollateralFactorBP is the max loan-to-value in basis points (e.g. 7000 = 70%).
	// Used to compute borrowing capacity.
	CollateralFactorBP int64
	// LiquidationThresholdBP is the threshold at which the position becomes
	// liquidatable (e.g. 8500 = 85%).
	LiquidationThresholdBP int64
	// BorrowValue is the market value of outstanding debt (principal + accrued interest).
	BorrowValue int64
}

// HealthFactorBPS computes the health factor in basis points:
//   HF_BP = collateralValue * liquidationThresholdBP / borrowValue
//
// A health factor >= BPDenom (10000) means the position is healthy.
// A health factor < BPDenom means under-collateralized and liquidatable.
// Returns MaxInt64 (infinite) when borrowValue is 0 (no debt).
func HealthFactorBPS(snap PositionSnapshot) int64 {
	if snap.BorrowValue == 0 {
		return MaxInt64
	}
	if snap.CollateralValue <= 0 {
		return 0
	}
	// HF_BP = collateralValue * liquidationThresholdBP / borrowValue
	// Use safe chunked multiplication to avoid int64 overflow.
	q := snap.CollateralValue / snap.BorrowValue
	r := snap.CollateralValue % snap.BorrowValue
	return q*snap.LiquidationThresholdBP + overflow.Mul64p(r, snap.LiquidationThresholdBP)/snap.BorrowValue
}

// IsLiquidatable reports whether a health factor (in basis points) indicates
// the position is eligible for liquidation (health factor < 1.0 = BPDenom).
func IsLiquidatable(hfBP int64) bool {
	return hfBP < BPDenom
}

// MaxBorrow computes the maximum borrow value allowed against collateral
// at the given collateral factor (loan-to-value).
func MaxBorrow(collateralValue int64, collateralFactorBP int64) int64 {
	if collateralFactorBP <= 0 || collateralFactorBP >= BPDenom {
		return 0
	}
	return overflow.Mul64p(collateralValue, collateralFactorBP) / BPDenom
}

// LiquidationRepayAmount computes the maximum borrow amount a liquidator can
// repay in a single liquidation, limited by the close factor.
// closeFactorBP is the max fraction of debt repayable per liquidation (e.g. 5000 = 50%).
func LiquidationRepayAmount(borrowValue int64, closeFactorBP int64) int64 {
	if closeFactorBP <= 0 || closeFactorBP >= BPDenom {
		return 0
	}
	return overflow.Mul64p(borrowValue, closeFactorBP) / BPDenom
}

// LiquidationCollateralSeized computes the collateral amount a liquidator
// receives for repaying repayBorrow of debt, including the liquidation incentive.
//
//   collateralSeized = repayBorrow * borrowPrice * (1 + incentiveBP/BPDenom) / collateralPrice
//
// All prices are in the same common unit per base token unit.
func LiquidationCollateralSeized(repayBorrow int64, liquidationIncentiveBP int64, borrowPrice int64, collateralPrice int64) int64 {
	if repayBorrow <= 0 || collateralPrice <= 0 {
		return 0
	}
	debtValue := overflow.Mul64p(repayBorrow, borrowPrice)
	incentiveFactor := BPDenom + liquidationIncentiveBP
	collateralValue := overflow.Mul64p(debtValue, incentiveFactor) / BPDenom
	return collateralValue / collateralPrice
}

// LiquidationCheck evaluates whether a position is liquidatable and, if so,
// how much debt can be repaid and how much collateral would be seized.
type LiquidationCheck struct {
	// Liquidatable is true when the position's health factor < 1.0.
	Liquidatable bool
	// HealthFactorBP is the position's health factor in basis points.
	HealthFactorBP int64
	// MaxRepay is the maximum borrow value the liquidator can repay.
	MaxRepay int64
	// CollateralSeized is the collateral amount the liquidator would receive.
	CollateralSeized int64
}

// CheckLiquidation evaluates a position for liquidation given market prices.
func CheckLiquidation(snap PositionSnapshot, closeFactorBP, liquidationIncentiveBP int64, borrowPrice int64, collateralPrice int64) LiquidationCheck {
	hfBP := HealthFactorBPS(snap)
	check := LiquidationCheck{
		Liquidatable:  IsLiquidatable(hfBP),
		HealthFactorBP: hfBP,
	}
	if !check.Liquidatable {
		return check
	}
	check.MaxRepay = LiquidationRepayAmount(snap.BorrowValue, closeFactorBP)
	if check.MaxRepay > snap.BorrowValue {
		check.MaxRepay = snap.BorrowValue
	}
	// Convert repay value to borrow token amount, then compute collateral seized.
	repayBorrow := check.MaxRepay / borrowPrice
	if repayBorrow == 0 && check.MaxRepay > 0 {
		repayBorrow = 1
	}
	check.CollateralSeized = LiquidationCollateralSeized(repayBorrow, liquidationIncentiveBP, borrowPrice, collateralPrice)
	return check
}
