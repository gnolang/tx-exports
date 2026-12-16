package health

import "testing"

func TestHealthFactorBPS(t *testing.T) {
	// No debt -> infinite health factor
	hf := HealthFactorBPS(PositionSnapshot{
		CollateralValue:       1000,
		CollateralFactorBP:    7000,
		LiquidationThresholdBP: 8500,
		BorrowValue:           0,
	})
	if hf != MaxInt64 {
		t.Fatalf("HealthFactorBPS with no debt = %d, want MaxInt64", hf)
	}

	// No collateral -> zero health factor
	hf = HealthFactorBPS(PositionSnapshot{
		CollateralValue:       0,
		CollateralFactorBP:    7000,
		LiquidationThresholdBP: 8500,
		BorrowValue:           100,
	})
	if hf != 0 {
		t.Fatalf("HealthFactorBPS with no collateral = %d, want 0", hf)
	}

	// Healthy: collateral=1000, LT=85%, borrow=500
	// HF_BP = 1000 * 8500 / 500 = 17000 (>= 10000 = healthy)
	hf = HealthFactorBPS(PositionSnapshot{
		CollateralValue:       1000,
		CollateralFactorBP:    7000,
		LiquidationThresholdBP: 8500,
		BorrowValue:           500,
	})
	if hf != 17000 {
		t.Fatalf("HealthFactorBPS(1000, 8500, 500) = %d, want 17000", hf)
	}

	// Under-collateralized: collateral=100, LT=85%, borrow=500
	// HF_BP = 100 * 8500 / 500 = 1700 (< 10000 = liquidatable)
	hf = HealthFactorBPS(PositionSnapshot{
		CollateralValue:       100,
		CollateralFactorBP:    7000,
		LiquidationThresholdBP: 8500,
		BorrowValue:           500,
	})
	if hf != 1700 {
		t.Fatalf("HealthFactorBPS(100, 8500, 500) = %d, want 1700", hf)
	}

	// Exactly at threshold: collateral=500, LT=85%, borrow=425
	// HF_BP = 500 * 8500 / 425 = 10000 (= BPDenom = exactly at threshold)
	hf = HealthFactorBPS(PositionSnapshot{
		CollateralValue:       500,
		CollateralFactorBP:    7000,
		LiquidationThresholdBP: 8500,
		BorrowValue:           425,
	})
	if hf != 10000 {
		t.Fatalf("HealthFactorBPS(500, 8500, 425) = %d, want 10000", hf)
	}
}

func TestIsLiquidatable(t *testing.T) {
	// Health factor at BPDenom (1.0) -> not liquidatable (< not <=)
	if IsLiquidatable(BPDenom) {
		t.Fatalf("IsLiquidatable(BPDenom) should be false")
	}

	// Health factor above BPDenom -> not liquidatable
	if IsLiquidatable(BPDenom + 100) {
		t.Fatalf("IsLiquidatable(BPDenom+100) should be false")
	}

	// Health factor below BPDenom -> liquidatable
	if !IsLiquidatable(BPDenom - 1) {
		t.Fatalf("IsLiquidatable(BPDenom-1) should be true")
	}

	// Zero health factor -> liquidatable
	if !IsLiquidatable(0) {
		t.Fatalf("IsLiquidatable(0) should be true")
	}
}

func TestMaxBorrow(t *testing.T) {
	// 0 collateral factor -> 0
	if got := MaxBorrow(1000, 0); got != 0 {
		t.Fatalf("MaxBorrow(1000, 0) = %d, want 0", got)
	}

	// 100% collateral factor -> 0 (capped, not allowed)
	if got := MaxBorrow(1000, BPDenom); got != 0 {
		t.Fatalf("MaxBorrow(1000, 10000) = %d, want 0", got)
	}

	// 70% LTV on 1000 collateral -> 700
	if got := MaxBorrow(1000, 7000); got != 700 {
		t.Fatalf("MaxBorrow(1000, 7000) = %d, want 700", got)
	}

	// 50% LTV on 2000 collateral -> 1000
	if got := MaxBorrow(2000, 5000); got != 1000 {
		t.Fatalf("MaxBorrow(2000, 5000) = %d, want 1000", got)
	}
}

func TestLiquidationRepayAmount(t *testing.T) {
	// 0 close factor -> 0
	if got := LiquidationRepayAmount(1000, 0); got != 0 {
		t.Fatalf("LiquidationRepayAmount(1000, 0) = %d, want 0", got)
	}

	// 50% close factor on 1000 debt -> 500
	if got := LiquidationRepayAmount(1000, 5000); got != 500 {
		t.Fatalf("LiquidationRepayAmount(1000, 5000) = %d, want 500", got)
	}

	// Close factor >= 100% -> 0 (capped)
	if got := LiquidationRepayAmount(1000, BPDenom); got != 0 {
		t.Fatalf("LiquidationRepayAmount(1000, 10000) = %d, want 0", got)
	}
}

func TestLiquidationCollateralSeized(t *testing.T) {
	// Repay 100 borrow at $1/borrow, 5% incentive, collateral at $2/collateral
	// debtValue = 100 * 1 = 100
	// collateralValue = 100 * 10500/10000 = 105
	// collateralSeized = 105 / 2 = 52 (integer division)
	seized := LiquidationCollateralSeized(100, 500, 1, 2)
	if seized != 52 {
		t.Fatalf("LiquidationCollateralSeized(100, 500BP, 1, 2) = %d, want 52", seized)
	}

	// Zero repay -> zero seized
	if seized := LiquidationCollateralSeized(0, 500, 1, 2); seized != 0 {
		t.Fatalf("LiquidationCollateralSeized(0, ...) = %d, want 0", seized)
	}

	// Zero collateral price -> zero seized
	if seized := LiquidationCollateralSeized(100, 500, 1, 0); seized != 0 {
		t.Fatalf("LiquidationCollateralSeized(..., 0 price) = %d, want 0", seized)
	}

	// 0 incentive -> seized = repayBorrow * borrowPrice / collateralPrice
	// = 100 * 1 / 2 = 50
	if seized := LiquidationCollateralSeized(100, 0, 1, 2); seized != 50 {
		t.Fatalf("LiquidationCollateralSeized(100, 0, 1, 2) = %d, want 50", seized)
	}
}

func TestCheckLiquidation(t *testing.T) {
	// Healthy position -> not liquidatable
	check := CheckLiquidation(
		PositionSnapshot{
			CollateralValue:       1000,
			CollateralFactorBP:    7000,
			LiquidationThresholdBP: 8500,
			BorrowValue:           500,
		},
		5000, 500, 1, 2,
	)
	if check.Liquidatable {
		t.Fatalf("Healthy position should not be liquidatable")
	}
	if check.HealthFactorBP != 17000 {
		t.Fatalf("HealthFactorBP = %d, want 17000", check.HealthFactorBP)
	}

	// Under-collateralized position -> liquidatable
	check = CheckLiquidation(
		PositionSnapshot{
			CollateralValue:       100,
			CollateralFactorBP:    7000,
			LiquidationThresholdBP: 8500,
			BorrowValue:           500,
		},
		5000, 500, 1, 2,
	)
	if !check.Liquidatable {
		t.Fatalf("Under-collateralized position should be liquidatable")
	}
	if check.MaxRepay == 0 {
		t.Fatalf("MaxRepay should be > 0 for liquidatable position")
	}
	if check.CollateralSeized == 0 {
		t.Fatalf("CollateralSeized should be > 0 for liquidatable position")
	}
}
