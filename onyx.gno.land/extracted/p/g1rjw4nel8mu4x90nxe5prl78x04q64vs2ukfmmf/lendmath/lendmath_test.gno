package lendmath

import (
	"math"
	"testing"
)

func eq(t *testing.T, name string, got, want int64) {
	t.Helper()
	if got != want {
		t.Errorf("%s: got %d, want %d", name, got, want)
	}
}

func mustPanic(t *testing.T, name string, f func()) {
	t.Helper()
	defer func() {
		if r := recover(); r == nil {
			t.Errorf("%s: expected panic", name)
		}
	}()
	f()
}

func TestMulDiv(t *testing.T) {
	eq(t, "simple", MulDiv(10, 3, 4), 7)
	eq(t, "up", MulDivUp(10, 3, 4), 8)
	eq(t, "exact up", MulDivUp(10, 4, 4), 10)
	// 128-bit intermediate: 9e15 * 1e8 / 1e6 would overflow int64 naively.
	eq(t, "wide", MulDiv(9_000_000_000_000_000, 100_000_000, 1_000_000), 900_000_000_000_000_000)
	mustPanic(t, "div0", func() { MulDiv(1, 1, 0) })
	mustPanic(t, "neg", func() { MulDiv(-1, 1, 1) })
	mustPanic(t, "overflow", func() { MulDiv(math.MaxInt64, 4, 1) })
}

func TestPow10(t *testing.T) {
	eq(t, "0", Pow10(0), 1)
	eq(t, "6", Pow10(6), 1_000_000)
	eq(t, "18", Pow10(18), 1_000_000_000_000_000_000)
	mustPanic(t, "19", func() { Pow10(19) })
}

var model = RateModel{BaseBps: 200, Slope1Bps: 800, Slope2Bps: 7_500, KinkBps: 8_000}

func TestRateModel(t *testing.T) {
	if err := model.Validate(); err != nil {
		t.Fatal(err)
	}
	eq(t, "util 0", model.BorrowRateBps(0), 200)
	eq(t, "util 40%", model.BorrowRateBps(4_000), 600)
	eq(t, "kink", model.BorrowRateBps(8_000), 1_000)
	eq(t, "util 90%", model.BorrowRateBps(9_000), 1_000+3_750)
	eq(t, "util 100%", model.BorrowRateBps(10_000), 8_500)
	// supply = 600 * 40% * (1-10%) = 216
	eq(t, "supply", model.SupplyRateBps(4_000, 1_000), 216)

	bad := RateModel{BaseBps: 0, Slope1Bps: 1, Slope2Bps: 1, KinkBps: 10_000}
	if bad.Validate() == nil {
		t.Error("kink at 100% must be invalid")
	}
	huge := RateModel{BaseBps: 90_000, Slope1Bps: 9_000, Slope2Bps: 9_000, KinkBps: 5_000}
	if huge.Validate() == nil {
		t.Error("rates above MaxRateBps must be invalid")
	}
}

func TestUtilization(t *testing.T) {
	eq(t, "none", Utilization(100, 0, 0), 0)
	eq(t, "half", Utilization(50, 50, 0), 5_000)
	eq(t, "reserves", Utilization(60, 50, 10), 5_000)
	eq(t, "drained", Utilization(0, 50, 60), BPS)
}

func TestAccrueIndex(t *testing.T) {
	// 10% APR for a full year doubles nothing but adds 10%.
	got := AccrueIndex(IndexScale, 1_000, SecondsPerYear)
	eq(t, "1y@10%", got, IndexScale+IndexScale/10)
	eq(t, "no time", AccrueIndex(IndexScale, 1_000, 0), IndexScale)
	// half a year at 10% -> +5%
	eq(t, "6m@10%", AccrueIndex(IndexScale, 1_000, SecondsPerYear/2), IndexScale+IndexScale/20)
}

func TestScaling(t *testing.T) {
	idx := IndexScale + IndexScale/10 // 1.1
	scaled := ScaleDown(1_000_000, idx)
	back := ScaleUp(scaled, idx)
	if back < 1_000_000 || back > 1_000_001 {
		t.Errorf("roundtrip: got %d", back)
	}
}

func TestShares(t *testing.T) {
	// first deposit is 1:1
	eq(t, "first", SharesForDeposit(1_000, 0, 0), 1_000)
	// pool doubled in value: new depositor gets half the shares
	eq(t, "after interest", SharesForDeposit(1_000, 1_000, 2_000), 500)
	// virtual offsets round in the pool's favour
	eq(t, "redeem", AssetsForShares(500, 1_500, 3_000), 999)
	// withdraw rounds shares up
	if SharesForWithdraw(1, 1_000, 3_000) < 1 {
		t.Error("withdraw must burn at least one share")
	}
}

func TestValue(t *testing.T) {
	// 2.5 tokens (6 decimals) at $4.00
	v := ValueOf(2_500_000, 4*PriceScale, 6)
	eq(t, "value", v, 10*PriceScale)
	eq(t, "inverse", AmountForValue(v, 4*PriceScale, 6), 2_500_000)
}

func TestHealthAndSeize(t *testing.T) {
	eq(t, "no debt", HealthFactor(100, 0), math.MaxInt64)
	eq(t, "1.5", HealthFactor(150, 100), 15_000)
	eq(t, "0.9", HealthFactor(90, 100), 9_000)

	// repay 100 USD-stable (6 dec @ $1) seize collateral @ $2 (6 dec) with 5% bonus
	seize := Seize(100_000_000, PriceScale, 6, 2*PriceScale, 6, 500)
	eq(t, "seize", seize, 52_500_000)
	repay := RepayForSeize(seize, 2*PriceScale, 6, PriceScale, 6, 500)
	eq(t, "repay for seize", repay, 100_000_000)
}
