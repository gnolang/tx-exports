package cdpmath

import "testing"

// ---- panic helpers -------------------------------------------------------

func didPanic(fn func()) (did bool) {
	defer func() {
		if recover() != nil {
			did = true
		}
	}()
	fn()
	return false
}

func mustPanic(t *testing.T, label string, fn func()) {
	t.Helper()
	if !didPanic(fn) {
		t.Errorf("%s: expected a panic, got none", label)
	}
}

func mustNotPanic(t *testing.T, label string, fn func()) {
	t.Helper()
	if didPanic(fn) {
		t.Errorf("%s: unexpected panic", label)
	}
}

func eq(t *testing.T, label string, got, want int64) {
	t.Helper()
	if got != want {
		t.Errorf("%s: got %d, want %d", label, got, want)
	}
}

// ---- shared fixture ------------------------------------------------------
//
// 100 GNOT at $0.05 = $5.00. The 200 percent limit is $2.50 of debt; the
// 160 percent liquidation point is $3.125 of debt.

const (
	px005  = int64(50000)     // $0.05 per GNOT
	col100 = int64(100000000) // 100 GNOT
	val5   = int64(5000000)   // $5.00
	lim250 = int64(2500000)   // $2.50, the 200 percent debt limit
	liq312 = int64(3125000)   // $3.125, the 160 percent point
)

// ---- validation ----------------------------------------------------------

func TestValidation(t *testing.T) {
	mustPanic(t, "amount zero", func() { MustValidAmount(0) })
	mustPanic(t, "amount below min", func() { MustValidAmount(MinAmountMicroWUSD - 1) })
	mustPanic(t, "amount above max", func() { MustValidAmount(MaxAmountMicroWUSD + 1) })
	mustNotPanic(t, "amount min", func() { MustValidAmount(MinAmountMicroWUSD) })
	mustNotPanic(t, "amount max", func() { MustValidAmount(MaxAmountMicroWUSD) })

	mustPanic(t, "collateral negative", func() { MustValidCollateral(-1) })
	mustPanic(t, "collateral dust", func() { MustValidCollateral(MinCollateralUgnot - 1) })
	mustPanic(t, "collateral above max", func() { MustValidCollateral(MaxCollateralUgnot + 1) })
	mustNotPanic(t, "collateral zero", func() { MustValidCollateral(0) })
	mustNotPanic(t, "collateral min", func() { MustValidCollateral(MinCollateralUgnot) })
	mustNotPanic(t, "collateral max", func() { MustValidCollateral(MaxCollateralUgnot) })

	mustPanic(t, "price zero", func() { MustValidPrice(0) })
	mustPanic(t, "price negative", func() { MustValidPrice(-1) })
	mustPanic(t, "price above max", func() { MustValidPrice(MaxPriceMicroUSD + 1) })
	mustNotPanic(t, "price one", func() { MustValidPrice(1) })
	mustNotPanic(t, "price max", func() { MustValidPrice(MaxPriceMicroUSD) })

	mustPanic(t, "debt negative", func() { MustValidDebt(-1) })
	mustPanic(t, "debt above ceiling", func() { MustValidDebt(DebtCeilingMicroWUSD + 1) })
	mustNotPanic(t, "debt zero", func() { MustValidDebt(0) })
	mustNotPanic(t, "debt ceiling", func() { MustValidDebt(DebtCeilingMicroWUSD) })

	mustPanic(t, "pool negative", func() { MustValidPool(-1) })
	mustPanic(t, "pool above max", func() { MustValidPool(MaxPoolWusdMicro + 1) })
	mustNotPanic(t, "pool zero", func() { MustValidPool(0) })
	mustNotPanic(t, "pool max", func() { MustValidPool(MaxPoolWusdMicro) })

	mustPanic(t, "shares negative", func() { MustValidShares(-1) })
	mustPanic(t, "shares above max", func() { MustValidShares(MaxTotalShares + 1) })
	mustNotPanic(t, "shares zero", func() { MustValidShares(0) })
	mustNotPanic(t, "shares max", func() { MustValidShares(MaxTotalShares) })
}

// ---- valuation -----------------------------------------------------------

func TestCollateralValue(t *testing.T) {
	eq(t, "zero collateral", CollateralValueMicroUSD(0, px005), 0)
	eq(t, "100 GNOT at 5 cents", CollateralValueMicroUSD(col100, px005), val5)
	eq(t, "fractional", CollateralValueMicroUSD(1234567, 50000), 61728)
	eq(t, "max bounds", CollateralValueMicroUSD(MaxCollateralUgnot, MaxPriceMicroUSD), 10000000000000000)

	mustPanic(t, "dust collateral", func() { CollateralValueMicroUSD(1, px005) })
	mustPanic(t, "zero price", func() { CollateralValueMicroUSD(col100, 0) })
}

// ---- fee -----------------------------------------------------------------

func TestMintingFee(t *testing.T) {
	eq(t, "1 WUSD", MintingFeeMicroWUSD(1000000), 10000)
	eq(t, "1,000 WUSD", MintingFeeMicroWUSD(MaxAmountMicroWUSD), 10000000)
	eq(t, "round up", MintingFeeMicroWUSD(1000001), 10001)
	eq(t, "round up near a hundredth", MintingFeeMicroWUSD(1000099), 10001)
	eq(t, "exact hundredth", MintingFeeMicroWUSD(1000100), 10001)

	eq(t, "debt 1 WUSD", DebtAfterMintMicroWUSD(1000000), 1010000)
	eq(t, "debt 1,000 WUSD", DebtAfterMintMicroWUSD(MaxAmountMicroWUSD), 1010000000)
	eq(t, "debt round up", DebtAfterMintMicroWUSD(1000001), 1010002)

	mustPanic(t, "fee dust", func() { MintingFeeMicroWUSD(0) })
	mustPanic(t, "fee over cap", func() { MintingFeeMicroWUSD(MaxAmountMicroWUSD + 1) })
}

// ---- risk ----------------------------------------------------------------

func TestMaxMint(t *testing.T) {
	eq(t, "200 percent boundary", MaxMintMicroWUSD(col100, px005, 0), 2475247)
	eq(t, "debt at the boundary", DebtAfterMintMicroWUSD(2475247), lim250)
	eq(t, "one micro over", DebtAfterMintMicroWUSD(2475248), lim250+1)
	eq(t, "with existing debt", MaxMintMicroWUSD(col100, px005, 2000000), 495049)
	eq(t, "at the limit", MaxMintMicroWUSD(col100, px005, lim250), 0)
	eq(t, "over the limit", MaxMintMicroWUSD(col100, px005, lim250+1), 0)
	eq(t, "no collateral", MaxMintMicroWUSD(0, px005, 0), 0)
	eq(t, "per-user cap", MaxMintMicroWUSD(MaxCollateralUgnot, MaxPriceMicroUSD, 0), 990099009)
	eq(t, "per-user cap debt", DebtAfterMintMicroWUSD(990099009), 1000000000)
}

func TestHealthFactor(t *testing.T) {
	eq(t, "no debt", HealthFactor100(col100, px005, 0), NoDebtHealthFactor100)
	eq(t, "200 percent position", HealthFactor100(col100, px005, lim250), 125)
	eq(t, "160 percent point", HealthFactor100(col100, px005, liq312), 100)
	eq(t, "one micro below the point", HealthFactor100(col100, px005, liq312+1), 99)
	eq(t, "max value and dust debt", HealthFactor100(MaxCollateralUgnot, MaxPriceMicroUSD, 1000000), 625000000000)

	mustPanic(t, "debt over ceiling", func() { HealthFactor100(col100, px005, DebtCeilingMicroWUSD+1) })
}

func TestIsLiquidatable(t *testing.T) {
	if IsLiquidatable(col100, px005, 0) {
		t.Errorf("zero debt must not be liquidatable")
	}
	if IsLiquidatable(col100, px005, lim250) {
		t.Errorf("200 percent must not be liquidatable")
	}
	if IsLiquidatable(col100, px005, liq312) {
		t.Errorf("exactly 160 percent must not be liquidatable")
	}
	if !IsLiquidatable(col100, px005, liq312+1) {
		t.Errorf("one micro above 160 percent must be liquidatable")
	}
	if !IsLiquidatable(col100, px005, 5000000) {
		t.Errorf("100 percent must be liquidatable")
	}
	// The remainder branch: value equals the floored threshold, but the
	// exact ratio is below 160 percent. 1 GNOT at price 1 is value 1;
	// debt 1 gives a scaled product of 16000, threshold 1, remainder 6000,
	// so the position is below 1.6 and must be liquidatable.
	if !IsLiquidatable(MinCollateralUgnot, 1, 1) {
		t.Errorf("value 1 debt 1 must be liquidatable via the remainder branch")
	}
}

func TestRepayCaps(t *testing.T) {
	eq(t, "half of 2.5", MaxRepayableMicroWUSD(lim250), 1250000)
	eq(t, "one micro", MaxRepayableMicroWUSD(1), 0)
	eq(t, "collateral cap", MaxRepayForCollateralMicroWUSD(col100, px005), 4545454)
	eq(t, "no collateral", MaxRepayForCollateralMicroWUSD(0, px005), 0)
	eq(t, "ceiling clamp", MaxRepayForCollateralMicroWUSD(MaxCollateralUgnot, MaxPriceMicroUSD), DebtCeilingMicroWUSD)
}

func TestSeize(t *testing.T) {
	eq(t, "1.25 WUSD at 5 cents", SeizeUgnotForRepayMicroWUSD(1250000, px005), 27500000)
	eq(t, "2.5 WUSD at 5 cents", SeizeUgnotForRepayMicroWUSD(2500000, px005), 55000000)
	eq(t, "one micro at one", SeizeUgnotForRepayMicroWUSD(1, 1), 1000000)

	mustPanic(t, "zero repay", func() { SeizeUgnotForRepayMicroWUSD(0, px005) })
	mustPanic(t, "repay over ceiling", func() { SeizeUgnotForRepayMicroWUSD(DebtCeilingMicroWUSD+1, px005) })
}

func TestGnotForWusd(t *testing.T) {
	eq(t, "2.5 WUSD at 5 cents", GnotForWusdCeil(2500000, px005), 50000000)
	eq(t, "one micro at three", GnotForWusdCeil(1, 3), 333334)
	eq(t, "ceiling at one", GnotForWusdCeil(DebtCeilingMicroWUSD, 1), 5000000000000000)

	mustPanic(t, "zero wusd", func() { GnotForWusdCeil(0, px005) })
	mustPanic(t, "zero price", func() { GnotForWusdCeil(1000000, 0) })
}

// ---- savings -------------------------------------------------------------

func TestSplitFee(t *testing.T) {
	pool, reserve := SplitFeeMicroWUSD(10000000, 0, 0)
	eq(t, "no savers pool", pool, 0)
	eq(t, "no savers reserve", reserve, 10000000)

	pool, reserve = SplitFeeMicroWUSD(10000000, 1000000, 1000000)
	eq(t, "90 percent pool", pool, 9000000)
	eq(t, "10 percent reserve", reserve, 1000000)

	pool, reserve = SplitFeeMicroWUSD(1, 1000000, 1000000)
	eq(t, "one micro pool floor", pool, 0)
	eq(t, "one micro reserve", reserve, 1)

	pool, reserve = SplitFeeMicroWUSD(10000000, MaxPoolWusdMicro, MaxTotalShares)
	eq(t, "capped pool", pool, 0)
	eq(t, "capped reserve", reserve, 10000000)

	pool, reserve = SplitFeeMicroWUSD(10000000, MaxPoolWusdMicro-1, MaxTotalShares)
	eq(t, "cap room one", pool, 1)
	eq(t, "cap remainder", reserve, 9999999)

	mustPanic(t, "pool below shares", func() { SplitFeeMicroWUSD(1, 100, 101) })
}

func TestShares(t *testing.T) {
	eq(t, "first deposit", SharesForDeposit(1000000, 0, 0), 1000000)
	eq(t, "after fees", SharesForDeposit(1000000, 1010000, 1000000), 990099)
	eq(t, "withdraw partial", AmountForWithdraw(990099, 1010000, 1000000), 999999)
	eq(t, "withdraw full", AmountForWithdraw(1000000, 1010000, 1000000), 1010000)
	eq(t, "withdraw zero", AmountForWithdraw(0, 1000000, 1000000), 0)

	mustPanic(t, "no shares", func() { AmountForWithdraw(0, 0, 0) })
	mustPanic(t, "shares over total", func() { AmountForWithdraw(1000001, 1000000, 1000000) })
	mustPanic(t, "pool below shares", func() { SharesForDeposit(1000000, 100, 101) })
	mustPanic(t, "pool with no shares", func() { SharesForDeposit(1000000, 100, 0) })
	mustPanic(t, "share cap", func() { SharesForDeposit(1000000000, 4900000000, 4900000000) })

	// A deposit adds its share-rounding discount to excess. At the exact cap,
	// accepting it would break the bounds used by later fee and withdrawal math.
	mustPanic(t, "deposit crosses excess cap", func() {
		SharesForDeposit(1000000, 2000000000, 1000000000)
	})
	mustPanic(t, "deposit crosses pool cap", func() {
		SharesForDeposit(1000000, MaxPoolWusdMicro, MaxTotalShares)
	})
	// This deposit's 499,751-micro discount lands exactly on the excess cap.
	got := SharesForDeposit(1000000, 2000000000, 1000499751)
	eq(t, "deposit landing exactly on excess cap", got, 500249)
	eq(t, "exact cap post-state", 2001000000-(1000499751+got), MaxPoolExcessMicroWUSD)
}

// ---- overflow boundaries -------------------------------------------------

func TestOverflowBoundaries(t *testing.T) {
	eq(t, "max value", CollateralValueMicroUSD(MaxCollateralUgnot, MaxPriceMicroUSD), 10000000000000000)
	eq(t, "max HF", HealthFactor100(MaxCollateralUgnot, MaxPriceMicroUSD, MinAmountMicroWUSD), 625000000000)
	eq(t, "max seize", SeizeUgnotForRepayMicroWUSD(DebtCeilingMicroWUSD, 1), 5500000000000000)
	eq(t, "max gnot", GnotForWusdCeil(DebtCeilingMicroWUSD, 1), 5000000000000000)

	// Full pool exit is exact and stays in range.
	pool := MaxPoolWusdMicro
	shares := MaxTotalShares
	eq(t, "full max pool exit", AmountForWithdraw(shares, pool, shares), pool)

	// A legal near-cap deposit exercises an 8e17 intermediate product. Its
	// post-state remains below all three pool and share bounds.
	nearCapShares := MaxTotalShares - MaxAmountMicroWUSD
	nearCapPool := nearCapShares + 800000000
	got := SharesForDeposit(MaxAmountMicroWUSD, nearCapPool, nearCapShares)
	eq(t, "near-cap deposit", got, 833333333)
	if nearCapPool+MaxAmountMicroWUSD > MaxPoolWusdMicro ||
		nearCapShares+got > MaxTotalShares ||
		nearCapPool+MaxAmountMicroWUSD-nearCapShares-got > MaxPoolExcessMicroWUSD {
		t.Error("near-cap deposit crossed a post-state bound")
	}
}
