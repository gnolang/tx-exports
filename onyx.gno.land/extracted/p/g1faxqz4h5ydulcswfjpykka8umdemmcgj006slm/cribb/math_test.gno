package cribb

import "testing"

// MILESTONE 01 TESTS - NOT YET EXECUTED BY THE AUTHOR.
//
// These tests were written in an environment with no Go or Gno toolchain.
// Literal expected values were recomputed independently with Python big
// integers (tools/crosscheck.py). Run `gno test -v .` locally and send the
// complete output to the auditors.

const testPrice uint64 = 2_000_000_000_000 // 2 GNOT per whole token (see types.go)

func testCfg() RiskConfig {
	return RiskConfig{
		LtvBps:                  7000,
		LiquidationThresholdBps: 8000,
		LiquidationBonusBps:     500,
		BaseRateBps:             200,
		SlopeLowBps:             800,
		SlopeHighBps:            30000,
		KinkBps:                 8000,
		ReserveFactorBps:        1000,
		CollateralDecimals:      6,
		MaxPriceAgeBlocks:       1000,
		MaxPriceJumpBps:         2000,
		MinDebtAssets:           1000,
	}
}

func testMarket() Market {
	return Market{
		Config:            testCfg(),
		TotalSupplyAssets: 1_000_000_000_000,
		TotalSupplyShares: 1_000_000_000_000_000_000,
		TotalBorrowAssets: 500_000_000_000,
		TotalBorrowShares: 500_000_000_000_000_000,
		LastAccrualHeight: 1000,
	}
}

func wantU(t *testing.T, label string, got, want uint64) {
	if got != want {
		t.Fatalf("%s: got %d want %d", label, got, want)
	}
}

func wantOK(t *testing.T, label string, err error) {
	if err != nil {
		t.Fatalf("%s: unexpected error: %s", label, err.Error())
	}
}

func wantErr(t *testing.T, label string, err error, want Error) {
	if err == nil {
		t.Fatalf("%s: expected error %s, got nil", label, string(want))
	}
	if err.Error() != string(want) {
		t.Fatalf("%s: expected error %s, got %s", label, string(want), err.Error())
	}
}

func wantBool(t *testing.T, label string, got, want bool) {
	if got != want {
		t.Fatalf("%s: unexpected boolean result", label)
	}
}

// ---------------------------------------------------------------------------
// Checked arithmetic
// ---------------------------------------------------------------------------

func TestSafeArithmetic(t *testing.T) {
	v, err := SafeAdd(1, 2)
	wantOK(t, "add", err)
	wantU(t, "add", v, 3)
	v, err = SafeAdd(MaxUint64, 0)
	wantOK(t, "add max+0", err)
	wantU(t, "add max+0", v, MaxUint64)
	_, err = SafeAdd(MaxUint64, 1)
	wantErr(t, "add overflow", err, ErrOverflow)

	v, err = SafeSub(5, 5)
	wantOK(t, "sub equal", err)
	wantU(t, "sub equal", v, 0)
	_, err = SafeSub(0, 1)
	wantErr(t, "sub underflow", err, ErrUnderflow)

	v, err = SafeMul(0, MaxUint64)
	wantOK(t, "mul zero", err)
	wantU(t, "mul zero", v, 0)
	v, err = SafeMul(4_294_967_295, 4_294_967_297) // 2^64 - 1 exactly
	wantOK(t, "mul boundary", err)
	wantU(t, "mul boundary", v, MaxUint64)
	_, err = SafeMul(4_294_967_296, 4_294_967_296) // 2^64
	wantErr(t, "mul overflow", err, ErrOverflow)
}

// ---------------------------------------------------------------------------
// mulDiv: rounding, 128/192-bit intermediates, zero denominators
// ---------------------------------------------------------------------------

func TestMulDivRounding(t *testing.T) {
	v, err := MulDivDown(10, 3, 4)
	wantOK(t, "down", err)
	wantU(t, "10*3/4 down", v, 7)
	v, err = MulDivUp(10, 3, 4)
	wantOK(t, "up", err)
	wantU(t, "10*3/4 up", v, 8)

	// Exact division: both directions agree.
	v, _ = MulDivDown(12, 1, 4)
	wantU(t, "exact down", v, 3)
	v, _ = MulDivUp(12, 1, 4)
	wantU(t, "exact up", v, 3)

	// Smallest non-zero remainder.
	v, _ = MulDivDown(1, 1, 3)
	wantU(t, "1/3 down", v, 0)
	v, _ = MulDivUp(1, 1, 3)
	wantU(t, "1/3 up", v, 1)

	// Zero numerator.
	v, err = MulDivUp(0, MaxUint64, 5)
	wantOK(t, "zero numerator", err)
	wantU(t, "zero numerator", v, 0)
}

func TestMulDivMaxValues(t *testing.T) {
	v, err := MulDivDown(MaxUint64, MaxUint64, MaxUint64)
	wantOK(t, "max*max/max", err)
	wantU(t, "max*max/max", v, MaxUint64)
	v, err = MulDivUp(MaxUint64, MaxUint64, MaxUint64)
	wantOK(t, "max*max/max up", err)
	wantU(t, "max*max/max up", v, MaxUint64)

	// The intermediate product (2^65 - 2) does not fit in 64 bits.
	v, err = MulDivDown(MaxUint64, 2, 2)
	wantOK(t, "max*2/2", err)
	wantU(t, "max*2/2", v, MaxUint64)

	// Result itself too large.
	_, err = MulDivDown(MaxUint64, 2, 1)
	wantErr(t, "max*2/1", err, ErrOverflow)
	_, err = MulDivDown(MaxUint64, MaxUint64, 1)
	wantErr(t, "max*max/1", err, ErrOverflow)
	_, err = MulDivUp(MaxUint64, MaxUint64, 1)
	wantErr(t, "max*max/1 up", err, ErrOverflow)

	// ceil/floor of Max/2 around the 2^63 boundary.
	v, _ = MulDivDown(MaxUint64, 1, 2)
	wantU(t, "max/2 down", v, 9_223_372_036_854_775_807)
	v, _ = MulDivUp(MaxUint64, 1, 2)
	wantU(t, "max/2 up", v, 9_223_372_036_854_775_808)
}

func TestMulDivDivisionByZero(t *testing.T) {
	_, err := MulDivDown(1, 1, 0)
	wantErr(t, "down /0", err, ErrDivisionByZero)
	_, err = MulDivUp(1, 1, 0)
	wantErr(t, "up /0", err, ErrDivisionByZero)
	_, err = MulDivDown(0, 0, 0)
	wantErr(t, "0*0/0", err, ErrDivisionByZero)
	_, err = mulDivFull(1, 1, 1, 5, 0, false)
	wantErr(t, "second denominator zero", err, ErrDivisionByZero)
}

func TestTripleProductPath(t *testing.T) {
	// 18-decimals collateral: 10 ugnot-million value at 1 GNOT/token = 10 tokens = 1e19 base units.
	cfg := testCfg()
	cfg.CollateralDecimals = 18
	v, err := ValueToCollateralDown(cfg, 10_000_000, 1_000_000_000_000)
	wantOK(t, "18 decimals", err)
	wantU(t, "18 decimals", v, 10_000_000_000_000_000_000)

	// 10x more value would need 1e20 base units: does not fit uint64.
	_, err = ValueToCollateralDown(cfg, 100_000_000, 1_000_000_000_000)
	wantErr(t, "18 decimals overflow", err, ErrOverflow)

	// Zero price.
	_, err = ValueToCollateralDown(cfg, 1, 0)
	wantErr(t, "zero price", err, ErrZeroPrice)

	// Invalid decimals.
	cfg.CollateralDecimals = 19
	_, err = CollateralValue(cfg, 1, 1)
	wantErr(t, "decimals 19", err, ErrInvalidDecimals)
}

// ---------------------------------------------------------------------------
// Risk configuration
// ---------------------------------------------------------------------------

func TestValidateRiskConfig(t *testing.T) {
	wantOK(t, "valid", ValidateRiskConfig(testCfg()))

	c := testCfg()
	c.LtvBps = 0
	wantErr(t, "ltv 0", ValidateRiskConfig(c), ErrInvalidLtv)
	c = testCfg()
	c.LtvBps = MaxLtvBps + 1
	wantErr(t, "ltv > max", ValidateRiskConfig(c), ErrInvalidLtv)

	c = testCfg()
	c.LiquidationThresholdBps = c.LtvBps // must be strictly greater
	wantErr(t, "LT == LTV", ValidateRiskConfig(c), ErrInvalidThreshold)
	c = testCfg()
	c.LiquidationThresholdBps = BpsScale + 1
	wantErr(t, "LT > 100%", ValidateRiskConfig(c), ErrInvalidThreshold)

	c = testCfg()
	c.LiquidationBonusBps = 0
	wantErr(t, "bonus 0", ValidateRiskConfig(c), ErrInvalidBonus)
	c = testCfg()
	c.LiquidationBonusBps = MaxLiquidationBonusBps + 1
	wantErr(t, "bonus > max", ValidateRiskConfig(c), ErrInvalidBonus)

	// Boundary of LT*(1+bonus) <= 1 at the maximum bonus: 8695*11500 <= 1e8 < 8696*11500.
	c = testCfg()
	c.LtvBps = 8500
	c.LiquidationThresholdBps = 8695
	c.LiquidationBonusBps = 1500
	wantOK(t, "max bonus boundary ok", ValidateRiskConfig(c))
	c.LiquidationThresholdBps = 8696
	wantErr(t, "max bonus boundary unsafe", ValidateRiskConfig(c), ErrLiquidationUnsafe)

	c = testCfg()
	c.LiquidationThresholdBps = 9600 // 9600 * 10500 > 1e8
	wantErr(t, "unsafe threshold", ValidateRiskConfig(c), ErrLiquidationUnsafe)

	c = testCfg()
	c.KinkBps = 0
	wantErr(t, "kink 0", ValidateRiskConfig(c), ErrInvalidKink)
	c = testCfg()
	c.KinkBps = BpsScale
	wantErr(t, "kink 100%", ValidateRiskConfig(c), ErrInvalidKink)

	c = testCfg()
	c.BaseRateBps = MaxBorrowRateBps + 1
	wantErr(t, "base too high", ValidateRiskConfig(c), ErrInvalidRate)
	c = testCfg()
	c.BaseRateBps = 50_000
	c.SlopeLowBps = 40_000
	c.SlopeHighBps = 20_000 // sum 110_000 > max
	wantErr(t, "rate sum too high", ValidateRiskConfig(c), ErrInvalidRate)

	c = testCfg()
	c.ReserveFactorBps = MaxReserveFactorBps + 1
	wantErr(t, "reserve factor", ValidateRiskConfig(c), ErrInvalidReserveFactor)

	c = testCfg()
	c.CollateralDecimals = 19
	wantErr(t, "decimals", ValidateRiskConfig(c), ErrInvalidDecimals)

	c = testCfg()
	c.MaxPriceAgeBlocks = 0
	wantErr(t, "age 0", ValidateRiskConfig(c), ErrInvalidOracleParams)
	c = testCfg()
	c.MaxPriceJumpBps = 0
	wantErr(t, "jump 0", ValidateRiskConfig(c), ErrInvalidOracleParams)
	c = testCfg()
	c.MaxPriceJumpBps = BpsScale + 1
	wantErr(t, "jump > 100%", ValidateRiskConfig(c), ErrInvalidOracleParams)

	c = testCfg()
	c.MinDebtAssets = 0
	wantErr(t, "min debt 0", ValidateRiskConfig(c), ErrInvalidMinDebt)
}

// ---------------------------------------------------------------------------
// Liquidity and utilization
// ---------------------------------------------------------------------------

func TestAvailableLiquidity(t *testing.T) {
	m := Market{TotalSupplyAssets: 1000, TotalBorrowAssets: 400}
	wantU(t, "normal", AvailableLiquidity(m), 600)
	m.TotalBorrowAssets = 1000
	wantU(t, "fully borrowed", AvailableLiquidity(m), 0)
	m.TotalBorrowAssets = 1500 // bad debt: borrows exceed supply
	wantU(t, "borrow > supply", AvailableLiquidity(m), 0)
	wantU(t, "empty", AvailableLiquidity(Market{}), 0)
	m = Market{TotalSupplyAssets: MaxUint64}
	wantU(t, "max supply", AvailableLiquidity(m), MaxUint64)
}

func TestUtilization(t *testing.T) {
	wantU(t, "empty market", Utilization(Market{}), 0)
	wantU(t, "no borrows", Utilization(Market{TotalSupplyAssets: 1000}), 0)
	wantU(t, "50%", Utilization(Market{TotalSupplyAssets: 1000, TotalBorrowAssets: 500}), 500_000_000_000_000_000)
	wantU(t, "100%", Utilization(Market{TotalSupplyAssets: 1000, TotalBorrowAssets: 1000}), WadScale)
	wantU(t, "borrow > supply capped", Utilization(Market{TotalSupplyAssets: 1000, TotalBorrowAssets: 5000}), WadScale)
	wantU(t, "borrows without supply", Utilization(Market{TotalBorrowAssets: 1}), WadScale)
	// Rounds down: 1/3.
	wantU(t, "1/3 rounds down", Utilization(Market{TotalSupplyAssets: 3, TotalBorrowAssets: 1}), 333_333_333_333_333_333)
	// Max values must not overflow.
	wantU(t, "max-1 / max", Utilization(Market{TotalSupplyAssets: MaxUint64, TotalBorrowAssets: MaxUint64 - 1}), 999_999_999_999_999_999)
}

// ---------------------------------------------------------------------------
// Kinked borrow rate
// ---------------------------------------------------------------------------

func TestBorrowRateKinked(t *testing.T) {
	cfg := testCfg()
	cases := []struct {
		util uint64
		want uint64
	}{
		{0, 20_000_000_000_000_000},                     // base 2%
		{400_000_000_000_000_000, 60_000_000_000_000_000}, // 40% util: 2% + 4%
		{800_000_000_000_000_000, 100_000_000_000_000_000}, // at kink: 2% + 8%
		{900_000_000_000_000_000, 1_600_000_000_000_000_000}, // 90%: 10% + 150%
		{WadScale, 3_100_000_000_000_000_000},            // 100%: 2% + 8% + 300%
	}
	for i := 0; i < len(cases); i++ {
		got, err := BorrowRateWad(cfg, cases[i].util)
		wantOK(t, "rate", err)
		wantU(t, "rate", got, cases[i].want)
	}

	_, err := BorrowRateWad(cfg, WadScale+1)
	wantErr(t, "util > 100%", err, ErrInvalidUtilization)

	bad := cfg
	bad.KinkBps = 0
	_, err = BorrowRateWad(bad, 0)
	wantErr(t, "invalid config", err, ErrInvalidKink)

	// Monotonic non-decreasing across the whole curve, including the kink.
	var prev uint64
	for u := uint64(0); u <= WadScale; u += 50_000_000_000_000_000 {
		got, err := BorrowRateWad(cfg, u)
		wantOK(t, "monotonic", err)
		if got < prev {
			t.Fatalf("rate decreased at util %d: %d < %d", u, got, prev)
		}
		prev = got
	}
}

// ---------------------------------------------------------------------------
// Interest accrual
// ---------------------------------------------------------------------------

func TestAccrueNoBorrowsAndNoTime(t *testing.T) {
	m := testMarket()
	m.TotalBorrowAssets = 0
	m.TotalBorrowShares = 0
	got, err := AccrueInterest(m, 1000+MaxAccrualBlocks*MaxAccrualChunks*5) // any interval is fine with no debt
	wantOK(t, "no borrows", err)
	wantU(t, "height moves", got.LastAccrualHeight, 1000+MaxAccrualBlocks*MaxAccrualChunks*5)
	wantU(t, "supply untouched", got.TotalSupplyAssets, m.TotalSupplyAssets)
	wantU(t, "no reserves", got.TotalReserves, 0)

	m = testMarket()
	got, err = AccrueInterest(m, 1000) // same height
	wantOK(t, "dt 0", err)
	if got != m {
		t.Fatalf("dt 0 must not change the market")
	}
}

func TestAccrueHeightRegression(t *testing.T) {
	m := testMarket()
	got, err := AccrueInterest(m, 999)
	wantErr(t, "regression", err, ErrHeightRegression)
	if got != m {
		t.Fatalf("market must be unchanged on error")
	}
}

func TestAccrueKnownIntervals(t *testing.T) {
	// supply 1e12, borrow 5e11 (50% utilization -> 7% APR), reserve factor 10%.
	// Expected values recomputed with Python big integers.
	cases := []struct {
		dt      uint64
		supply  uint64
		borrow  uint64
		reserve uint64
	}{
		{1, 1_000_000_004_995, 500_000_005_549, 554},
		{10, 1_000_000_049_943, 500_000_055_492, 5_549},
		{1000, 1_000_004_994_292, 500_005_549_213, 554_921},
		{BlocksPerYear, 1_031_499_999_999, 534_999_999_998, 3_499_999_999},
	}
	for i := 0; i < len(cases); i++ {
		m := testMarket()
		got, err := AccrueInterest(m, m.LastAccrualHeight+cases[i].dt)
		wantOK(t, "accrue", err)
		wantU(t, "supply", got.TotalSupplyAssets, cases[i].supply)
		wantU(t, "borrow", got.TotalBorrowAssets, cases[i].borrow)
		wantU(t, "reserves", got.TotalReserves, cases[i].reserve)
		wantU(t, "height", got.LastAccrualHeight, m.LastAccrualHeight+cases[i].dt)

		// Conservation: borrower growth == lender growth + reserve growth.
		borrowGrowth := got.TotalBorrowAssets - m.TotalBorrowAssets
		supplyGrowth := got.TotalSupplyAssets - m.TotalSupplyAssets
		if borrowGrowth != supplyGrowth+got.TotalReserves-m.TotalReserves {
			t.Fatalf("interest not conserved at dt %d", cases[i].dt)
		}
		// Share counts never change by accrual.
		wantU(t, "supply shares", got.TotalSupplyShares, m.TotalSupplyShares)
		wantU(t, "borrow shares", got.TotalBorrowShares, m.TotalBorrowShares)
	}
}

func TestAccrueMonotonicInTime(t *testing.T) {
	var prevBorrow uint64
	dts := []uint64{1, 2, 10, 100, 1000, 100000, 1000000, BlocksPerYear}
	for i := 0; i < len(dts); i++ {
		m := testMarket()
		got, err := AccrueInterest(m, m.LastAccrualHeight+dts[i])
		wantOK(t, "monotonic", err)
		if got.TotalBorrowAssets < prevBorrow {
			t.Fatalf("debt decreased with longer interval at dt %d", dts[i])
		}
		prevBorrow = got.TotalBorrowAssets
	}
}

func TestAccrueChunkedLongInterval(t *testing.T) {
	// Two years = two one-year chunks with compounding between them.
	m := testMarket()
	dt := BlocksPerYear * 2
	got, err := AccrueInterest(m, m.LastAccrualHeight+dt)
	wantOK(t, "2 years", err)
	wantU(t, "supply", got.TotalSupplyAssets, 1_066_103_582_158)
	wantU(t, "borrow", got.TotalBorrowAssets, 573_448_424_619)
	wantU(t, "reserves", got.TotalReserves, 7_344_842_461)
	wantU(t, "height", got.LastAccrualHeight, m.LastAccrualHeight+dt)

	// Beyond MaxAccrualChunks years: rejected, market unchanged.
	over := MaxAccrualBlocks*MaxAccrualChunks + 1
	got, err = AccrueInterest(m, m.LastAccrualHeight+over)
	wantErr(t, "too long", err, ErrAccrualTooLong)
	if got != m {
		t.Fatalf("market must be unchanged on error")
	}
	// Exactly the maximum is accepted.
	_, err = AccrueInterest(m, m.LastAccrualHeight+MaxAccrualBlocks*MaxAccrualChunks)
	wantOK(t, "exact max interval", err)
}

func TestAccrueTinyInterestDoesNotAdvanceHeight(t *testing.T) {
	// Debt so small that one block accrues 0: the market must be returned
	// unchanged so elapsed blocks keep accumulating (anti-rounding-grief).
	m := Market{
		Config:            testCfg(),
		TotalSupplyAssets: 1_000_000,
		TotalSupplyShares: 1_000_000_000_000,
		TotalBorrowAssets: 1000,
		TotalBorrowShares: 1_000_000_000,
		LastAccrualHeight: 500,
	}
	got, err := AccrueInterest(m, 501)
	wantOK(t, "tiny", err)
	if got != m {
		t.Fatalf("zero-interest accrual must leave the market untouched")
	}
	// After enough blocks the accumulated interval does accrue, from the
	// ORIGINAL height (nothing was lost).
	got, err = AccrueInterest(m, 500+BlocksPerYear)
	wantOK(t, "tiny long", err)
	if got.TotalBorrowAssets <= m.TotalBorrowAssets {
		t.Fatalf("a full year must accrue some interest on 1000 ugnot of debt")
	}
	wantU(t, "height", got.LastAccrualHeight, 500+BlocksPerYear)
}

func TestAccrueInvalidConfigLeavesMarketUnchanged(t *testing.T) {
	m := testMarket()
	m.Config.KinkBps = 0
	got, err := AccrueInterest(m, 2000)
	wantErr(t, "bad config", err, ErrInvalidKink)
	if got != m {
		t.Fatalf("market must be unchanged on error")
	}
}

func TestAccrueOverflowRejected(t *testing.T) {
	m := testMarket()
	m.TotalBorrowAssets = MaxUint64 - 1
	m.TotalSupplyAssets = MaxUint64
	got, err := AccrueInterest(m, m.LastAccrualHeight+BlocksPerYear)
	if err == nil {
		t.Fatalf("accrual that overflows uint64 must be rejected")
	}
	if got != m {
		t.Fatalf("market must be unchanged on error")
	}
}

// ---------------------------------------------------------------------------
// Asset <-> share conversion
// ---------------------------------------------------------------------------

func TestSharesEmptyMarket(t *testing.T) {
	m := Market{}
	s, err := SharesForSupplyDeposit(m, 1000)
	wantOK(t, "first deposit", err)
	wantU(t, "first deposit shares", s, 1_000_000_000) // assets * VirtualUnits

	m.TotalSupplyAssets = 1000
	m.TotalSupplyShares = s
	a, err := AssetsForSupplyShares(m, s)
	wantOK(t, "redeem all", err)
	wantU(t, "redeem all", a, 1000)

	w, err := SharesForSupplyWithdraw(m, 1000)
	wantOK(t, "withdraw all", err)
	wantU(t, "withdraw all shares", w, s)

	_, err = SharesForSupplyDeposit(m, 0)
	wantErr(t, "deposit 0", err, ErrZeroAmount)
	_, err = SharesForSupplyWithdraw(m, 0)
	wantErr(t, "withdraw 0", err, ErrZeroAmount)
	_, err = SharesForBorrow(m, 0)
	wantErr(t, "borrow 0", err, ErrZeroAmount)
	_, err = SharesForRepay(m, 0)
	wantErr(t, "repay 0", err, ErrZeroAmount)

	// Zero shares redeem to zero assets.
	a, err = AssetsForSupplyShares(m, 0)
	wantOK(t, "redeem 0", err)
	wantU(t, "redeem 0", a, 0)
}

func TestSharesZeroMintRejected(t *testing.T) {
	// Pool where one asset is worth more than 3e6 shares: depositing 1 asset
	// would mint 0 shares. It must be rejected, not accepted for free.
	m := Market{TotalSupplyAssets: 1_000_000_000_000, TotalSupplyShares: 2_000_000}
	_, err := SharesForSupplyDeposit(m, 1)
	wantErr(t, "zero mint", err, ErrZeroShares)

	// Repay too small to burn one debt share is rejected.
	b := Market{TotalBorrowAssets: 1_000_000_000_000, TotalBorrowShares: 1_000_000}
	_, err = SharesForRepay(b, 1)
	wantErr(t, "zero burn", err, ErrZeroShares)
}

func TestSharesOverflowRejected(t *testing.T) {
	m := Market{TotalSupplyAssets: 10, TotalSupplyShares: MaxUint64}
	_, err := SharesForSupplyDeposit(m, 1)
	wantErr(t, "totalShares + virtual overflows", err, ErrOverflow)

	// totalShares + minted would overflow.
	m = Market{TotalSupplyAssets: 0, TotalSupplyShares: MaxUint64 - 1_000_000_000_000}
	_, err = SharesForSupplyDeposit(m, 10_000_000)
	if err == nil {
		t.Fatalf("minting past uint64 total shares must be rejected")
	}
}

func TestDonationInflationAttack(t *testing.T) {
	// Attacker is first depositor with 1 ugnot, then inflates the share
	// price by raising TotalSupplyAssets by 1e12 WITHOUT minting shares
	// (modelling a donation counted by the pool). Cross-checked in Python.
	m := Market{}
	attShares, err := SharesForSupplyDeposit(m, 1)
	wantOK(t, "attacker deposit", err)
	wantU(t, "attacker shares", attShares, 1_000_000)
	m.TotalSupplyAssets = 1
	m.TotalSupplyShares = attShares

	donation := uint64(1_000_000_000_000)
	m.TotalSupplyAssets += donation

	// A tiny victim deposit is REJECTED rather than silently stolen.
	_, err = SharesForSupplyDeposit(m, 1)
	wantErr(t, "tiny victim deposit", err, ErrZeroShares)

	// A 1-GNOT victim deposit mints shares, but the loss is bounded.
	victim := uint64(1_000_000)
	vShares, err := SharesForSupplyDeposit(m, victim)
	wantOK(t, "victim deposit", err)
	wantU(t, "victim shares", vShares, 1)
	m.TotalSupplyAssets += victim
	m.TotalSupplyShares += vShares

	vOut, _ := AssetsForSupplyShares(m, vShares)
	aOut, _ := AssetsForSupplyShares(m, attShares)
	wantU(t, "victim redeemable", vOut, 500_000)
	wantU(t, "attacker redeemable", aOut, 500_000_250_000)

	// The invariants that matter:
	if vOut > victim {
		t.Fatalf("victim must never gain from a deposit")
	}
	if aOut >= 1+donation {
		t.Fatalf("attack must be unprofitable: attacker spent %d got %d", 1+donation, aOut)
	}
	// NOTE: the victim still loses ~50% here. Virtual shares make the attack
	// unprofitable; they do not make it harmless. The realm must add a
	// minimum-shares / slippage guard (see SECURITY_NOTES).
}

func TestRoundingDirections(t *testing.T) {
	totals := [][2]uint64{
		{0, 0},
		{1000, 1_000_000_000},
		{1_000_000_000_000, 1_000_000_000_000_000_000},
		{777_777_777, 12_345_678_901},
	}
	amounts := []uint64{1, 2, 3, 999, 1_000_000, 123_456_789}
	for i := 0; i < len(totals); i++ {
		ta := totals[i][0]
		ts := totals[i][1]
		for j := 0; j < len(amounts); j++ {
			a := amounts[j]

			// Deposit then redeem can never return more than was paid.
			s, err := ConvertToSharesDown(a, ta, ts)
			wantOK(t, "down", err)
			back, err := ConvertToAssetsDown(s, ta, ts)
			wantOK(t, "back", err)
			if back > a {
				t.Fatalf("deposit/redeem round trip created value: %d -> %d", a, back)
			}

			// Withdrawing exactly `a` burns shares worth at least `a`.
			su, err := ConvertToSharesUp(a, ta, ts)
			wantOK(t, "up", err)
			worth, err := ConvertToAssetsDown(su, ta, ts)
			wantOK(t, "worth", err)
			if worth < a {
				t.Fatalf("withdraw burned too few shares: %d worth %d", a, worth)
			}

			// Borrowing exactly `a` records debt of at least `a`.
			debt, err := ConvertToAssetsUp(su, ta, ts)
			wantOK(t, "debt", err)
			if debt < a {
				t.Fatalf("recorded debt %d below borrowed %d", debt, a)
			}

			// Repaying `a` relieves at most `a` of debt.
			rs, err := ConvertToSharesDown(a, ta, ts)
			wantOK(t, "repay shares", err)
			relief, err := ConvertToAssetsUp(rs, ta, ts)
			wantOK(t, "relief", err)
			if relief > a {
				t.Fatalf("repay of %d relieved %d of debt", a, relief)
			}

			// Up never below Down.
			if su < s {
				t.Fatalf("round-up shares below round-down shares")
			}
		}
	}
}

func TestBorrowSharesAndDebt(t *testing.T) {
	m := Market{}
	s, err := SharesForBorrow(m, 1000)
	wantOK(t, "first borrow", err)
	wantU(t, "first borrow shares", s, 1_000_000_000)
	m.TotalBorrowAssets = 1000
	m.TotalBorrowShares = s
	d, err := DebtAssets(m, s)
	wantOK(t, "debt", err)
	wantU(t, "debt", d, 1000)
}

// ---------------------------------------------------------------------------
// Oracle price validation
// ---------------------------------------------------------------------------

func TestValidatePrice(t *testing.T) {
	cfg := testCfg() // age 1000 blocks, jump 20%
	prev := PriceObservation{Price: 1_000_000, Height: 100}

	// First observation: only zero / future / stale checks apply.
	wantOK(t, "first price", ValidatePrice(cfg, PriceObservation{}, false, PriceObservation{Price: 5, Height: 100}, 100))
	wantErr(t, "zero price", ValidatePrice(cfg, PriceObservation{}, false, PriceObservation{Price: 0, Height: 100}, 100), ErrZeroPrice)
	wantErr(t, "future height", ValidatePrice(cfg, prev, true, PriceObservation{Price: 1_000_000, Height: 201}, 200), ErrFuturePriceHeight)
	wantOK(t, "height == now", ValidatePrice(cfg, prev, true, PriceObservation{Price: 1_000_000, Height: 200}, 200))

	// Staleness boundary: age exactly 1000 is fine, 1001 is not.
	wantOK(t, "age == max", ValidatePrice(cfg, PriceObservation{}, false, PriceObservation{Price: 7, Height: 100}, 1100))
	wantErr(t, "age > max", ValidatePrice(cfg, PriceObservation{}, false, PriceObservation{Price: 7, Height: 100}, 1101), ErrStalePrice)

	// Jump boundaries (20% of 1_000_000 = 200_000), up and down.
	wantOK(t, "up exactly 20%", ValidatePrice(cfg, prev, true, PriceObservation{Price: 1_200_000, Height: 150}, 150))
	wantErr(t, "up just over", ValidatePrice(cfg, prev, true, PriceObservation{Price: 1_200_001, Height: 150}, 150), ErrPriceJump)
	wantOK(t, "down exactly 20%", ValidatePrice(cfg, prev, true, PriceObservation{Price: 800_000, Height: 150}, 150))
	wantErr(t, "down just over", ValidatePrice(cfg, prev, true, PriceObservation{Price: 799_999, Height: 150}, 150), ErrPriceJump)

	// Height regression versus the previous accepted observation.
	wantErr(t, "height regression", ValidatePrice(cfg, prev, true, PriceObservation{Price: 1_000_000, Height: 99}, 150), ErrPriceHeightRegression)
	wantOK(t, "same height", ValidatePrice(cfg, prev, true, PriceObservation{Price: 1_100_000, Height: 100}, 150))

	// Corrupt previous observation.
	wantErr(t, "zero prev", ValidatePrice(cfg, PriceObservation{Price: 0, Height: 1}, true, PriceObservation{Price: 5, Height: 100}, 100), ErrZeroPrice)

	// Extreme values must not overflow.
	big := PriceObservation{Price: MaxUint64, Height: 100}
	wantOK(t, "max price unchanged", ValidatePrice(cfg, big, true, PriceObservation{Price: MaxUint64, Height: 100}, 100))
	wantErr(t, "max -> 1", ValidatePrice(cfg, big, true, PriceObservation{Price: 1, Height: 100}, 100), ErrPriceJump)
}

// ---------------------------------------------------------------------------
// Valuation, health factor, borrowing power
// ---------------------------------------------------------------------------

func TestCollateralValue(t *testing.T) {
	cfg := testCfg()
	v, err := CollateralValue(cfg, 100_000_000, testPrice) // 100 tokens at 2 GNOT
	wantOK(t, "value", err)
	wantU(t, "value", v, 200_000_000)

	v, err = CollateralValue(cfg, 0, testPrice)
	wantOK(t, "zero collateral", err)
	wantU(t, "zero collateral", v, 0)

	// Rounds down: 1 base unit = 2 ugnot exactly here; use a price that gives a fraction.
	v, err = CollateralValue(cfg, 1, 1_500_000_000_000) // 1.5 ugnot
	wantOK(t, "fraction", err)
	wantU(t, "fraction floors", v, 1)

	_, err = CollateralValue(cfg, 1, 0)
	wantErr(t, "zero price", err, ErrZeroPrice)

	c0 := cfg
	c0.CollateralDecimals = 0
	_, err = CollateralValue(c0, MaxUint64, MaxUint64)
	wantErr(t, "value overflow", err, ErrOverflow)
}

func TestHealthFactorAndLiquidatable(t *testing.T) {
	cfg := testCfg()
	coll := uint64(100_000_000) // value 2e8 ugnot; threshold power 1.6e8; max borrow 1.4e8

	hf, err := HealthFactor(cfg, coll, 140_000_000, testPrice)
	wantOK(t, "hf at max ltv", err)
	wantU(t, "hf at max ltv", hf, 1_142_857_142_857_142_857)
	liq, err := IsLiquidatable(cfg, coll, 140_000_000, testPrice)
	wantOK(t, "liq at max ltv", err)
	wantBool(t, "healthy at max ltv", liq, false)

	// Exactly at the threshold: HF == 1.0 and NOT liquidatable.
	hf, _ = HealthFactor(cfg, coll, 160_000_000, testPrice)
	wantU(t, "hf at threshold", hf, WadScale)
	liq, _ = IsLiquidatable(cfg, coll, 160_000_000, testPrice)
	wantBool(t, "at threshold", liq, false)

	// One unit above: HF < 1.0 and liquidatable (the two are equivalent).
	hf, _ = HealthFactor(cfg, coll, 160_000_001, testPrice)
	if hf >= WadScale {
		t.Fatalf("hf must be below 1.0 just above threshold, got %d", hf)
	}
	liq, _ = IsLiquidatable(cfg, coll, 160_000_001, testPrice)
	wantBool(t, "just above threshold", liq, true)

	// Zero debt.
	hf, err = HealthFactor(cfg, coll, 0, testPrice)
	wantOK(t, "no debt", err)
	wantU(t, "no debt hf", hf, MaxHealthFactor)
	liq, _ = IsLiquidatable(cfg, coll, 0, testPrice)
	wantBool(t, "no debt not liquidatable", liq, false)

	// Saturation for enormous over-collateralisation.
	hf, err = HealthFactor(cfg, 1_000_000_000_000, 1, testPrice)
	wantOK(t, "saturation", err)
	wantU(t, "saturation", hf, MaxHealthFactor)

	// No collateral, some debt.
	hf, err = HealthFactor(cfg, 0, 5, testPrice)
	wantOK(t, "no collateral", err)
	wantU(t, "no collateral hf", hf, 0)
	liq, _ = IsLiquidatable(cfg, 0, 5, testPrice)
	wantBool(t, "no collateral liquidatable", liq, true)

	// Zero price is an error, never "infinitely healthy" or "infinitely unhealthy".
	_, err = HealthFactor(cfg, coll, 1, 0)
	wantErr(t, "hf zero price", err, ErrZeroPrice)
	_, err = IsLiquidatable(cfg, coll, 1, 0)
	wantErr(t, "liq zero price", err, ErrZeroPrice)

	// Price drop flips health: halve the price at the threshold debt.
	liq, _ = IsLiquidatable(cfg, coll, 160_000_000, testPrice/2)
	wantBool(t, "after price drop", liq, true)
}

func TestMaxBorrow(t *testing.T) {
	cfg := testCfg()
	coll := uint64(100_000_000)
	mb, err := MaxBorrowAssets(cfg, coll, testPrice)
	wantOK(t, "max borrow", err)
	wantU(t, "max borrow", mb, 140_000_000)

	add, err := MaxAdditionalBorrow(cfg, coll, testPrice, 100_000_000)
	wantOK(t, "additional", err)
	wantU(t, "additional", add, 40_000_000)
	add, _ = MaxAdditionalBorrow(cfg, coll, testPrice, 140_000_000)
	wantU(t, "at max", add, 0)
	add, _ = MaxAdditionalBorrow(cfg, coll, testPrice, 150_000_000)
	wantU(t, "above max", add, 0)

	mb, _ = MaxBorrowAssets(cfg, 0, testPrice)
	wantU(t, "no collateral", mb, 0)

	// 1 base unit is worth 2 ugnot; 70% of 2 = 1.4 -> floors to 1.
	mb, _ = MaxBorrowAssets(cfg, 1, testPrice)
	wantU(t, "dust collateral floors", mb, 1)

	_, err = MaxBorrowAssets(cfg, coll, 0)
	wantErr(t, "zero price", err, ErrZeroPrice)

	// Max LTV is always strictly inside the liquidation threshold: a position
	// borrowed to the max is never immediately liquidatable.
	collaterals := []uint64{1, 7, 1000, 123_456, 100_000_000, 9_999_999_999}
	for i := 0; i < len(collaterals); i++ {
		maxB, err := MaxBorrowAssets(cfg, collaterals[i], testPrice)
		wantOK(t, "loop max", err)
		if maxB == 0 {
			continue
		}
		liq, err := IsLiquidatable(cfg, collaterals[i], maxB, testPrice)
		wantOK(t, "loop liq", err)
		if liq {
			t.Fatalf("position borrowed to max LTV is liquidatable (collateral %d)", collaterals[i])
		}
	}
}

// ---------------------------------------------------------------------------
// Liquidation
// ---------------------------------------------------------------------------

func TestLiquidationPartial(t *testing.T) {
	cfg := testCfg()
	// collateral 1e8 (value 2e8), debt 1.8e8 > threshold 1.6e8.
	r, err := CalcLiquidation(cfg, 100_000_000, 180_000_000, testPrice, 1_000_000_000_000)
	wantOK(t, "partial", err)
	wantU(t, "repay is close factor", r.RepayAssets, 90_000_000)
	wantU(t, "seize incl. 5% bonus", r.SeizeCollateral, 47_250_000)
	wantU(t, "remaining debt", r.RemainingDebt, 90_000_000)
	wantU(t, "remaining collateral", r.RemainingCollateral, 52_750_000)
	wantU(t, "no bad debt", r.BadDebt, 0)

	// Liquidator asks for less than the cap.
	r, err = CalcLiquidation(cfg, 100_000_000, 180_000_000, testPrice, 10_000_000)
	wantOK(t, "small request", err)
	wantU(t, "repay", r.RepayAssets, 10_000_000)
	wantU(t, "seize", r.SeizeCollateral, 5_250_000)
	wantU(t, "remaining debt", r.RemainingDebt, 170_000_000)
	wantU(t, "remaining collateral", r.RemainingCollateral, 94_750_000)
}

func TestLiquidationRejections(t *testing.T) {
	cfg := testCfg()
	_, err := CalcLiquidation(cfg, 100_000_000, 160_000_000, testPrice, 1000) // exactly at threshold
	wantErr(t, "healthy", err, ErrPositionHealthy)
	_, err = CalcLiquidation(cfg, 100_000_000, 180_000_000, testPrice, 0)
	wantErr(t, "zero request", err, ErrZeroAmount)
	_, err = CalcLiquidation(cfg, 100_000_000, 0, testPrice, 1000)
	wantErr(t, "no debt", err, ErrNoDebt)
	_, err = CalcLiquidation(cfg, 100_000_000, 180_000_000, 0, 1000)
	wantErr(t, "zero price", err, ErrZeroPrice)

	// Zero collateral: nothing to seize.
	_, err = CalcLiquidation(cfg, 0, 1000, testPrice, 1000)
	wantErr(t, "no collateral", err, ErrInsufficientCollateral)

	// Repay so small the seize amount rounds to zero collateral units.
	_, err = CalcLiquidation(cfg, 100_000_000, 180_000_000, testPrice, 1)
	wantErr(t, "dust repay", err, ErrDustLiquidation)
}

func TestLiquidationInsufficientCollateral(t *testing.T) {
	cfg := testCfg()
	// collateral 1e7 (value 2e7) against 1.8e8 debt: deeply underwater.
	r, err := CalcLiquidation(cfg, 10_000_000, 180_000_000, testPrice, 1_000_000_000_000)
	wantOK(t, "underwater", err)
	wantU(t, "repay limited by collateral value", r.RepayAssets, 19_047_619) // floor(2e7 / 1.05)
	wantU(t, "seize all collateral", r.SeizeCollateral, 10_000_000)
	wantU(t, "remaining debt", r.RemainingDebt, 160_952_381)
	wantU(t, "remaining collateral", r.RemainingCollateral, 0)
	wantU(t, "bad debt reported", r.BadDebt, 160_952_381)
}

func TestLiquidationDust(t *testing.T) {
	cfg := testCfg()

	// Collateral dust: 1 base unit (value 2 ugnot), debt 10 ugnot.
	r, err := CalcLiquidation(cfg, 1, 10, testPrice, 1_000_000)
	wantOK(t, "collateral dust", err)
	wantU(t, "repay", r.RepayAssets, 1)
	wantU(t, "seize", r.SeizeCollateral, 1)
	wantU(t, "remaining debt", r.RemainingDebt, 9)
	wantU(t, "bad debt", r.BadDebt, 9)

	// Debt dust rule: 50% would leave 850 < MinDebtAssets (1000), so the whole
	// 1700 may be repaid. This is the only case exceeding the close factor.
	r, err = CalcLiquidation(cfg, 1000, 1700, testPrice, 1_000_000)
	wantOK(t, "debt dust", err)
	wantU(t, "repay all", r.RepayAssets, 1700)
	wantU(t, "seize", r.SeizeCollateral, 892)
	wantU(t, "remaining debt", r.RemainingDebt, 0)
	wantU(t, "remaining collateral", r.RemainingCollateral, 108)
	wantU(t, "no bad debt", r.BadDebt, 0)

	// MaxLiquidatableDebt boundaries.
	m, err := MaxLiquidatableDebt(cfg, 10_000)
	wantOK(t, "max liquidatable", err)
	wantU(t, "50% of 10000", m, 5000) // remaining 5000 >= 1000
	m, _ = MaxLiquidatableDebt(cfg, 2000)
	wantU(t, "remaining exactly min debt", m, 1000) // 2000-1000 = 1000, not < 1000
	m, _ = MaxLiquidatableDebt(cfg, 1999)
	wantU(t, "1999: remaining 1000 is not below min", m, 999)
	m, _ = MaxLiquidatableDebt(cfg, 1998)
	wantU(t, "1998: remaining 999 is below min", m, 1998)
	m, _ = MaxLiquidatableDebt(cfg, 1)
	wantU(t, "debt 1 rounds to zero, so full", m, 1)
}

func TestLiquidationBoundsInvariant(t *testing.T) {
	cfg := testCfg()
	collaterals := []uint64{100_000_000, 50_000_000, 10_000_000, 3_000_000}
	debts := []uint64{200_000_000, 500_000_000, 3_000_000_000}
	requests := []uint64{1_000_000, 50_000_000, 1_000_000_000_000}
	for i := 0; i < len(collaterals); i++ {
		for j := 0; j < len(debts); j++ {
			for k := 0; k < len(requests); k++ {
				coll := collaterals[i]
				debt := debts[j]
				req := requests[k]
				r, err := CalcLiquidation(cfg, coll, debt, testPrice, req)
				wantOK(t, "invariant call", err)

				maxRepay, _ := MaxLiquidatableDebt(cfg, debt)
				if r.RepayAssets == 0 || r.RepayAssets > req || r.RepayAssets > maxRepay || r.RepayAssets > debt {
					t.Fatalf("repay %d out of bounds (req %d max %d debt %d)", r.RepayAssets, req, maxRepay, debt)
				}
				if r.SeizeCollateral == 0 || r.SeizeCollateral > coll {
					t.Fatalf("seize %d out of bounds (collateral %d)", r.SeizeCollateral, coll)
				}
				if r.RemainingDebt != debt-r.RepayAssets || r.RemainingCollateral != coll-r.SeizeCollateral {
					t.Fatalf("remaining balances inconsistent")
				}
				// The liquidator never pays more than the seized collateral is worth.
				value, err := CollateralValue(cfg, r.SeizeCollateral, testPrice)
				wantOK(t, "seized value", err)
				if value < r.RepayAssets {
					t.Fatalf("liquidator overpays: repay %d for collateral worth %d", r.RepayAssets, value)
				}
				// Bad debt is reported iff collateral is exhausted with debt left.
				if r.BadDebt != 0 && (r.RemainingCollateral != 0 || r.BadDebt != r.RemainingDebt) {
					t.Fatalf("bad debt reported inconsistently")
				}
				if r.RemainingCollateral == 0 && r.RemainingDebt > 0 && r.BadDebt != r.RemainingDebt {
					t.Fatalf("bad debt not reported")
				}
			}
		}
	}
}
