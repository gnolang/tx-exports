package math

import (
	"testing"
)

// TestUtilizationBPS verifies utilization calculation.
func TestUtilizationBPS(t *testing.T) {
	// No supply -> 0 utilization
	if got := UtilizationBPS(100, 0); got != 0 {
		t.Fatalf("UtilizationBPS(100, 0) = %d, want 0", got)
	}
	// No borrow -> 0 utilization
	if got := UtilizationBPS(0, 1000); got != 0 {
		t.Fatalf("UtilizationBPS(0, 1000) = %d, want 0", got)
	}
	// Half utilization -> 5000 BP
	if got := UtilizationBPS(500, 1000); got != 5000 {
		t.Fatalf("UtilizationBPS(500, 1000) = %d, want 5000", got)
	}
	// Full utilization -> 10000 BP
	if got := UtilizationBPS(1000, 1000); got != BPDenom {
		t.Fatalf("UtilizationBPS(1000, 1000) = %d, want %d", got, BPDenom)
	}
	// Overfull -> capped at 10000 BP
	if got := UtilizationBPS(2000, 1000); got != BPDenom {
		t.Fatalf("UtilizationBPS(2000, 1000) = %d, want %d", got, BPDenom)
	}
}

// TestNewKinkModel verifies per-block rate conversion.
func TestNewKinkModel(t *testing.T) {
	// 0 APY -> 0 per-block rate
	model := NewKinkModel(0, 8000, 0, 0, 0)
	if model.BaseRateNano != 0 {
		t.Fatalf("BaseRateNano = %d, want 0", model.BaseRateNano)
	}
	if model.KinkUtilizationBP != 8000 {
		t.Fatalf("KinkUtilizationBP = %d, want 8000", model.KinkUtilizationBP)
	}

	// 10% APY base -> positive per-block rate
	model = NewKinkModel(1000, 8000, 0, 0, 0)
	if model.BaseRateNano <= 0 {
		t.Fatalf("BaseRateNano = %d, want > 0", model.BaseRateNano)
	}
	// Sanity: 10% APY per block should be ~1000 * NanoRay / (10000 * 2102400) ≈ 47
	if model.BaseRateNano > 1000 {
		t.Fatalf("BaseRateNano = %d, want <= 1000", model.BaseRateNano)
	}
}

// TestBorrowRateNanoBelowKink verifies linear rate growth below the kink.
func TestBorrowRateNanoBelowKink(t *testing.T) {
	model := KinkModel{
		BaseRateNano:        100,
		KinkUtilizationBP:   8000,
		BaseMultiplierNano:  1000,
		JumpMultiplierNano:  5000,
	}

	// At 0% utilization -> base rate
	if got := BorrowRateNano(model, 0); got != 100 {
		t.Fatalf("BorrowRateNano(0) = %d, want 100", got)
	}

	// At kink (8000 BP) -> base + multiplier
	if got := BorrowRateNano(model, 8000); got != 1100 {
		t.Fatalf("BorrowRateNano(8000) = %d, want 1100", got)
	}

	// At half kink (4000 BP) -> base + half multiplier
	if got := BorrowRateNano(model, 4000); got != 600 {
		t.Fatalf("BorrowRateNano(4000) = %d, want 600", got)
	}
}

// TestBorrowRateNanoAboveKink verifies jump multiplier above the kink.
func TestBorrowRateNanoAboveKink(t *testing.T) {
	model := KinkModel{
		BaseRateNano:        100,
		KinkUtilizationBP:   8000,
		BaseMultiplierNano:  1000,
		JumpMultiplierNano:  5000,
	}

	// Just above kink (8001 BP) -> base + multiplier + small jump
	got := BorrowRateNano(model, 8001)
	want := int64(100 + 1000 + 5000*1/2000) // 1100 + 25 = 1125
	if got != want {
		t.Fatalf("BorrowRateNano(8001) = %d, want %d", got, want)
	}

	// At 100% utilization -> base + multiplier + full jump
	if got := BorrowRateNano(model, 10000); got != 6100 {
		t.Fatalf("BorrowRateNano(10000) = %d, want 6100", got)
	}
}

// TestSupplyRateNano verifies supply rate derivation.
func TestSupplyRateNano(t *testing.T) {
	// Zero borrow rate -> zero supply rate
	if got := SupplyRateNano(0, 5000, 1000); got != 0 {
		t.Fatalf("SupplyRateNano(0, 5000, 1000) = %d, want 0", got)
	}

	// Zero utilization -> zero supply rate
	if got := SupplyRateNano(1000, 0, 1000); got != 0 {
		t.Fatalf("SupplyRateNano(1000, 0, 1000) = %d, want 0", got)
	}

	// 100% utilization, 0 reserve factor -> supply rate = borrow rate
	if got := SupplyRateNano(1000, 10000, 0); got != 1000 {
		t.Fatalf("SupplyRateNano(1000, 10000, 0) = %d, want 1000", got)
	}

	// 50% utilization, 10% reserve -> supplyRate = 1000 * 5000/10000 * 9000/10000 = 450
	if got := SupplyRateNano(1000, 5000, 1000); got != 450 {
		t.Fatalf("SupplyRateNano(1000, 5000, 1000) = %d, want 450", got)
	}
}

// TestInterestAccrued verifies safe interest calculation.
func TestInterestAccrued(t *testing.T) {
	// Zero principal -> zero interest
	if got := InterestAccrued(0, 100, 100); got != 0 {
		t.Fatalf("InterestAccrued(0, 100, 100) = %d, want 0", got)
	}

	// Zero rate -> zero interest
	if got := InterestAccrued(1000, 0, 100); got != 0 {
		t.Fatalf("InterestAccrued(1000, 0, 100) = %d, want 0", got)
	}

	// Zero blocks -> zero interest
	if got := InterestAccrued(1000, 100, 0); got != 0 {
		t.Fatalf("InterestAccrued(1000, 100, 0) = %d, want 0", got)
	}

	// principal = Ray (1e18), rateNano = NanoRay (100% per block), 1 block
	// interest = 1e18 * 1e9 * 1 / 1e9 = 1e18
	if got := InterestAccrued(Ray, NanoRay, 1); got != Ray {
		t.Fatalf("InterestAccrued(Ray, NanoRay, 1) = %d, want %d", got, Ray)
	}

	// principal = Ray, rateNano = 1, blocks = NanoRay
	// interest = 1e18 * 1 * 1e9 / 1e9 = 1e18
	if got := InterestAccrued(Ray, 1, NanoRay); got != Ray {
		t.Fatalf("InterestAccrued(Ray, 1, NanoRay) = %d, want %d", got, Ray)
	}

	// Small principal, small rate
	got := InterestAccrued(100, 10, 5)
	want := int64(100) * int64(10) * int64(5) / int64(NanoRay) // = 5000 / 1e9 = 0
	if got != want {
		t.Fatalf("InterestAccrued(100, 10, 5) = %d, want %d", got, want)
	}
}

// TestAccumulateIndex verifies index growth.
func TestAccumulateIndex(t *testing.T) {
	// Zero rate -> index unchanged
	if got := AccumulateIndex(Ray, 0, 100); got != Ray {
		t.Fatalf("AccumulateIndex(Ray, 0, 100) = %d, want %d", got, Ray)
	}

	// Zero blocks -> index unchanged
	if got := AccumulateIndex(Ray, 100, 0); got != Ray {
		t.Fatalf("AccumulateIndex(Ray, 100, 0) = %d, want %d", got, Ray)
	}

	// Index grows with interest
	got := AccumulateIndex(Ray, NanoRay, 1)
	want := Ray + Ray // 1e18 + 1e18 = 2e18 (100% per block on index of 1.0)
	if got != want {
		t.Fatalf("AccumulateIndex(Ray, NanoRay, 1) = %d, want %d", got, want)
	}
}

// TestMaxBorrowable verifies LTV calculation.
func TestMaxBorrowable(t *testing.T) {
	// 0 LTV -> 0 borrowable
	if got := MaxBorrowable(1000, 0); got != 0 {
		t.Fatalf("MaxBorrowable(1000, 0) = %d, want 0", got)
	}

	// 100% LTV -> 0 (capped, not allowed)
	if got := MaxBorrowable(1000, BPDenom); got != 0 {
		t.Fatalf("MaxBorrowable(1000, 10000) = %d, want 0", got)
	}

	// 70% LTV on 1000 collateral -> 700 borrowable
	if got := MaxBorrowable(1000, 7000); got != 700 {
		t.Fatalf("MaxBorrowable(1000, 7000) = %d, want 700", got)
	}

	// 50% LTV on 2000 collateral -> 1000 borrowable
	if got := MaxBorrowable(2000, 5000); got != 1000 {
		t.Fatalf("MaxBorrowable(2000, 5000) = %d, want 1000", got)
	}
}
