// Step 8 deterministic accounting scenarios. The independent Python model in
// build-scripts/bank_v2_accounting_crosscheck.py derives and asserts the same
// fixture numbers. These tests additionally check live token and native-coin
// custody after every accepted operation.
package bank

import (
	"testing"

	"chain/banker"

	"gno.land/p/g14xvxs5ml67ggynte5rpysnq9q5cv976lrxfnlh/waag/cdpmath/v0"
)

// scenarioInvariants checks the whole realm, not only the row touched by the
// last call. It is deliberately test-only so production reads stay cheap.
func scenarioInvariants(t *testing.T, where string) {
	t.Helper()
	eq(t, where+": supply equals debt plus bad debt",
		TotalSupply(), totalDebtMicroWUSD+badDebtMicroWUSD)
	eq(t, where+": realm WUSD custody", Token.BalanceOf(poolAddr),
		poolWusdMicro+reserveWusdMicro)
	eq(t, where+": realm GNOT custody",
		banker.NewReadonlyBanker().GetCoin(poolAddr, "ugnot"),
		totalCollateralUgnot+reserveGnotUgnot)

	if totalDebtMicroWUSD < 0 || totalDebtMicroWUSD > cdpmath.DebtCeilingMicroWUSD {
		t.Errorf("%s: total debt out of range: %d", where, totalDebtMicroWUSD)
	}
	if badDebtMicroWUSD < 0 || reserveWusdMicro < 0 || reserveGnotUgnot < 0 {
		t.Errorf("%s: negative reserve or bad debt", where)
	}
	if poolWusdMicro < totalShares || poolWusdMicro > cdpmath.MaxPoolWusdMicro {
		t.Errorf("%s: invalid pool %d with shares %d", where, poolWusdMicro, totalShares)
	}
	if totalShares < 0 || totalShares > cdpmath.MaxTotalShares {
		t.Errorf("%s: shares out of range: %d", where, totalShares)
	}
	if poolWusdMicro-totalShares > cdpmath.MaxPoolExcessMicroWUSD {
		t.Errorf("%s: pool excess above cap", where)
	}

	var positionCollateral, positionDebt int64
	positions.Iterate("", "", func(key string, value any) bool {
		p, ok := value.(*position)
		if !ok || p == nil {
			t.Errorf("%s: invalid position row at %s", where, key)
			return false
		}
		if p.debt() == 0 && p.collateralUgnot == 0 {
			t.Errorf("%s: empty position row at %s", where, key)
		}
		if p.debt() > 0 && p.collateralUgnot == 0 {
			t.Errorf("%s: unbacked debt at %s", where, key)
		}
		if p.debt() < 0 || p.debt() > cdpmath.PerUserDebtCapMicroWUSD ||
			p.debtPrincipalMicroWUSD < 0 || p.debtFeeMicroWUSD < 0 {
			t.Errorf("%s: invalid position debt at %s", where, key)
		}
		if p.collateralUgnot < 0 || p.collateralUgnot > cdpmath.MaxCollateralUgnot ||
			(p.collateralUgnot > 0 && p.collateralUgnot < cdpmath.MinCollateralUgnot) {
			t.Errorf("%s: invalid position collateral at %s", where, key)
		}
		positionCollateral += p.collateralUgnot
		positionDebt += p.debt()
		return false
	})
	eq(t, where+": position collateral sum", positionCollateral, totalCollateralUgnot)
	eq(t, where+": position debt sum", positionDebt, totalDebtMicroWUSD)

	var shareSum int64
	saverShares.Iterate("", "", func(key string, value any) bool {
		shares, ok := value.(int64)
		if !ok || shares <= 0 {
			t.Errorf("%s: invalid saver row at %s", where, key)
			return false
		}
		shareSum += shares
		return false
	})
	eq(t, where+": saver share sum", shareSum, totalShares)
}

func scenarioMint(cur realm, t *testing.T, who address, collateral, amount int64, where string) {
	t.Helper()
	mintAs(cur, who, collateral, amount)
	scenarioInvariants(t, where)
}

func scenarioDeposit(cur realm, t *testing.T, who address, amount int64, where string) {
	t.Helper()
	depositAs(cur, who, amount)
	scenarioInvariants(t, where)
}

func scenarioWithdraw(cur realm, t *testing.T, who address, shares int64, where string) int64 {
	t.Helper()
	before := BalanceOf(who)
	withdrawAs(cur, who, shares)
	scenarioInvariants(t, where)
	return BalanceOf(who) - before
}

// Fixture A: full lifecycle at $0.045.
func TestScenarioFixtureAFullLifecycle(cur realm, t *testing.T) {
	setupV2(cur, 20000, basePrice)
	scenarioMint(cur, t, bob, 1_000_000_000, 10_000_000, "A1 mint bob")
	eq(t, "A1 bob debt", DebtOf(bob), 10_100_000)
	eq(t, "A1 reserve", reserveWusdMicro, 100_000)

	scenarioMint(cur, t, carol, 5_000_000_000, 50_000_000, "A2 mint carol")
	eq(t, "A2 carol debt", DebtOf(carol), 50_500_000)
	eq(t, "A2 reserve", reserveWusdMicro, 600_000)
	eq(t, "A2 supply", TotalSupply(), 60_600_000)

	scenarioDeposit(cur, t, bob, 5_000_000, "A3 bob saves")
	eq(t, "A3 bob shares", SaverSharesOf(bob), 5_000_000)
	eq(t, "A3 bob WUSD left", BalanceOf(bob), 5_000_000)

	scenarioDeposit(cur, t, carol, 20_000_000, "A4 carol saves")
	eq(t, "A4 pool", poolWusdMicro, 25_000_000)
	eq(t, "A4 shares", totalShares, 25_000_000)
	eq(t, "A4 supply unchanged", TotalSupply(), 60_600_000)

	scenarioMint(cur, t, dave, 2_000_000_000, 20_000_000, "A5 mint dave")
	eq(t, "A5 dave debt", DebtOf(dave), 20_200_000)
	eq(t, "A5 pool fee cut", poolWusdMicro, 25_180_000)
	eq(t, "A5 reserve fee cut", reserveWusdMicro, 620_000)
	eq(t, "A5 bob savings value", SavingsBalanceOf(bob), 5_036_000)
	eq(t, "A5 supply", TotalSupply(), 80_800_000)

	repayAs(cur, bob, 1_000_000)
	scenarioInvariants(t, "A6 bob repays")
	eq(t, "A6 bob debt", DebtOf(bob), 9_100_000)
	eq(t, "A6 total debt", totalDebtMicroWUSD, 79_800_000)

	addCollateralAs(cur, carol, 1_000_000_000)
	scenarioInvariants(t, "A7 carol adds")
	eq(t, "A7 carol collateral", CollateralOf(carol), 6_000_000_000)
	eq(t, "A7 total collateral", totalCollateralUgnot, 9_000_000_000)

	removeAs(cur, carol, 500_000_000)
	scenarioInvariants(t, "A8 carol removes")
	eq(t, "A8 carol collateral", CollateralOf(carol), 5_500_000_000)
	eq(t, "A8 total collateral", totalCollateralUgnot, 8_500_000_000)

	bobSharesBefore := SaverSharesOf(bob)
	scenarioDeposit(cur, t, bob, 1_000_000, "A9 bob saves again")
	second := SaverSharesOf(bob) - bobSharesBefore
	eq(t, "A9 second deposit shares", second, 992_851)
	eq(t, "A9 pool", poolWusdMicro, 26_180_000)
	eq(t, "A9 total shares", totalShares, 25_992_851)
	eq(t, "A9 bob WUSD left", BalanceOf(bob), 3_000_000)

	paid := scenarioWithdraw(cur, t, bob, second, "A10 bob withdraws")
	eq(t, "A10 withdrawal rounds down", paid, 999_999)
	eq(t, "A10 pool keeps one micro", poolWusdMicro, 25_180_001)
	eq(t, "A10 bob original shares", SaverSharesOf(bob), 5_000_000)
	eq(t, "A10 total shares", totalShares, 25_000_000)

	removeAs(cur, bob, 400_000_000)
	scenarioInvariants(t, "A11 bob removes")
	eq(t, "A11 bob collateral", CollateralOf(bob), 600_000_000)
	eq(t, "A11 total collateral", totalCollateralUgnot, 8_100_000_000)
	eq(t, "A12 final debt", totalDebtMicroWUSD, 79_800_000)
	eq(t, "A12 final reserve", reserveWusdMicro, 620_000)
}

// Fixture B: the same position through 20, 30 and 50 percent price drops.
func TestScenarioFixtureBPriceDrops(cur realm, t *testing.T) {
	setupV2(cur, 20500, basePrice)
	scenarioMint(cur, t, bob, 1_000_000_000, 20_000_000, "B1 mint")
	debt := DebtOf(bob)
	eq(t, "B1 debt", debt, 20_200_000)

	crashTo(cur, 36000)
	scenarioInvariants(t, "B2 minus 20 percent")
	ratio := cdpmath.CollateralValueMicroUSD(CollateralOf(bob), 36000) * 1000000 / debt
	eq(t, "B2 ratio", ratio, 1_782_178)
	if cdpmath.IsLiquidatable(CollateralOf(bob), 36000, debt) {
		t.Error("B2 must stay healthy")
	}

	crashTo(cur, 31500)
	scenarioInvariants(t, "B3 minus 30 percent")
	ratio = cdpmath.CollateralValueMicroUSD(CollateralOf(bob), 31500) * 1000000 / debt
	eq(t, "B3 ratio", ratio, 1_559_405)
	if !cdpmath.IsLiquidatable(CollateralOf(bob), 31500, debt) {
		t.Error("B3 must be liquidatable")
	}

	crashTo(cur, 22500)
	scenarioInvariants(t, "B4 minus 50 percent")
	ratio = cdpmath.CollateralValueMicroUSD(CollateralOf(bob), 22500) * 1000000 / debt
	eq(t, "B4 ratio", ratio, 1_113_861)
	if !cdpmath.IsLiquidatable(CollateralOf(bob), 22500, debt) {
		t.Error("B4 must be liquidatable")
	}

	exactValue := debt * cdpmath.LiquidationThresholdBps / cdpmath.BpsScale
	exactPrice := exactValue * cdpmath.MicroScale / CollateralOf(bob)
	if cdpmath.IsLiquidatable(CollateralOf(bob), exactPrice, debt) {
		t.Error("B5 exactly 160 percent must be healthy")
	}
	if !cdpmath.IsLiquidatable(CollateralOf(bob), exactPrice-1, debt) {
		t.Error("B6 one price micro below must be liquidatable")
	}
	if !cdpmath.IsLiquidatable(CollateralOf(bob), exactPrice, debt+1) {
		t.Error("B7 one debt micro above must be liquidatable")
	}
	if cdpmath.IsLiquidatable(CollateralOf(bob), exactPrice, debt-1) {
		t.Error("B8 one debt micro below must stay healthy")
	}
}

// Fixture C: collateral-capped liquidation, reserve absorption and bad debt.
func TestScenarioFixtureCBadDebt(cur realm, t *testing.T) {
	setupV2(cur, 21000, basePrice)
	scenarioMint(cur, t, dave, 1_000_000_000, 10_000_000, "C1 mint dave")
	scenarioMint(cur, t, carol, 250_000_000_000, 100_000_000, "C1 mint carol")
	eq(t, "C1 reserve", reserveWusdMicro, 1_100_000)
	eq(t, "C1 carol debt", DebtOf(carol), 101_000_000)

	crashTo(cur, 1000)
	scenarioInvariants(t, "C2 crash")
	if !cdpmath.IsLiquidatable(CollateralOf(dave), 1000, DebtOf(dave)) {
		t.Fatal("C2 dave must be liquidatable")
	}
	if cdpmath.IsLiquidatable(CollateralOf(carol), 1000, DebtOf(carol)) {
		t.Fatal("C2 carol must stay healthy")
	}
	repayCap := cdpmath.MaxRepayableMicroWUSD(DebtOf(dave))
	if collateralCap := cdpmath.MaxRepayForCollateralMicroWUSD(CollateralOf(dave), 1000); collateralCap < repayCap {
		repayCap = collateralCap
	}
	eq(t, "C3 collateral cap", repayCap, 909_090)

	carolBefore := banker.NewReadonlyBanker().GetCoin(carol, "ugnot")
	liquidateAs(cur, carol, dave, repayCap)
	scenarioInvariants(t, "C4 liquidation and write-off")
	eq(t, "C4 seized GNOT", banker.NewReadonlyBanker().GetCoin(carol, "ugnot")-carolBefore, 999_999_000)
	eq(t, "C4 dust", reserveGnotUgnot, 1_000)
	eq(t, "C4 uncovered bad debt", badDebtMicroWUSD, 8_090_910)
	eq(t, "C4 remaining debt", totalDebtMicroWUSD, 101_000_000)
	if getPosition(dave) != nil {
		t.Error("C4 dave position must be gone")
	}

	scenarioMint(cur, t, erin, 1_000_000_000_000, 100_000_000, "C5 later mint")
	eq(t, "C5 reserve rebuilt", reserveWusdMicro, 1_000_000)
	eq(t, "C5 bad debt disclosed", badDebtMicroWUSD, 8_090_910)
}

// Fixture D: three savers exit in a different order after three fee splits.
func TestScenarioFixtureDSavingsRun(cur realm, t *testing.T) {
	setupV2(cur, 21500, basePrice)
	for _, who := range []address{bob, carol, dave} {
		scenarioMint(cur, t, who, 10_000_000_000, 100_000_000, "D1 initial mint")
	}
	scenarioDeposit(cur, t, bob, 50_000_000, "D1 bob saves")
	scenarioDeposit(cur, t, carol, 30_000_000, "D1 carol saves")
	scenarioDeposit(cur, t, dave, 20_000_000, "D1 dave saves")
	eq(t, "D1 pool", poolWusdMicro, 100_000_000)
	eq(t, "D1 shares", totalShares, 100_000_000)

	for _, who := range []address{erin, alice, bob} {
		scenarioMint(cur, t, who, 10_000_000_000, 100_000_000, "D2 fee mint")
	}
	eq(t, "D2 pool", poolWusdMicro, 102_700_000)
	eq(t, "D2 shares", totalShares, 100_000_000)

	davePaid := scenarioWithdraw(cur, t, dave, SaverSharesOf(dave), "D3 dave exits")
	carolPaid := scenarioWithdraw(cur, t, carol, SaverSharesOf(carol), "D3 carol exits")
	bobPaid := scenarioWithdraw(cur, t, bob, SaverSharesOf(bob), "D3 bob exits")
	eq(t, "D3 dave payout", davePaid, 20_540_000)
	eq(t, "D3 carol payout", carolPaid, 30_810_000)
	eq(t, "D3 bob payout", bobPaid, 51_350_000)
	eq(t, "D4 pool empty", poolWusdMicro, 0)
	eq(t, "D4 shares empty", totalShares, 0)
	eq(t, "D5 saver gain equals fees", davePaid+carolPaid+bobPaid-100_000_000, 2_700_000)
	eq(t, "D5 supply equals debt", TotalSupply(), totalDebtMicroWUSD)
}
