// Step 8 deterministic properties. No wall clock, external randomness or
// third-party dependency is used. The independent Python model runs the much
// larger stateful sequence; these properties pin the same mathematical bounds
// inside the Gno VM.
package bank

import (
	"testing"

	"gno.land/p/g14xvxs5ml67ggynte5rpysnq9q5cv976lrxfnlh/waag/cdpmath/v0"
)

type propertySequence struct {
	state int64
}

func (s *propertySequence) next() int64 {
	// The state stays below 2^31, so the multiplication stays below 2^62.
	s.state = (s.state*1103515245 + 12345) % 2147483648
	return s.state
}

func trySharesForDeposit(amount, pool, shares int64) (got int64, ok bool) {
	defer func() {
		if recover() != nil {
			got = 0
			ok = false
		}
	}()
	return cdpmath.SharesForDeposit(amount, pool, shares), true
}

func TestPropertyMintAndFeeBounds(t *testing.T) {
	rng := propertySequence{state: 17}
	checked := 0
	for i := 0; i < 2000; i++ {
		collateral := cdpmath.MinCollateralUgnot + rng.next()%(cdpmath.MaxCollateralUgnot-cdpmath.MinCollateralUgnot+1)
		price := int64(1) + rng.next()%cdpmath.MaxPriceMicroUSD
		existing := rng.next() % (cdpmath.PerUserDebtCapMicroWUSD + 1)
		amount := cdpmath.MaxMintMicroWUSD(collateral, price, existing)
		if amount < cdpmath.MinAmountMicroWUSD {
			continue
		}
		fee := cdpmath.MintingFeeMicroWUSD(amount)
		if fee*100 < amount || (fee-1)*100 >= amount {
			t.Fatalf("fee is not ceil(amount/100): amount %d fee %d", amount, fee)
		}
		newDebt := existing + cdpmath.DebtAfterMintMicroWUSD(amount)
		limitDebt := cdpmath.CollateralValueMicroUSD(collateral, price) / 2
		if newDebt > limitDebt || newDebt > cdpmath.PerUserDebtCapMicroWUSD {
			t.Fatalf("max mint crossed a bound: debt %d limit %d", newDebt, limitDebt)
		}
		checked++
	}
	if checked < 100 {
		t.Fatalf("too few mint property cases: %d", checked)
	}
}

func TestPropertyFeeSplitConservationAndSharePrice(t *testing.T) {
	rng := propertySequence{state: 101}
	for i := 0; i < 2000; i++ {
		shares := rng.next() % cdpmath.MaxTotalShares
		excess := rng.next() % (cdpmath.MaxPoolExcessMicroWUSD + 1)
		pool := shares + excess
		fee := int64(1) + rng.next()%cdpmath.MaxAmountMicroWUSD
		poolCut, reserveCut := cdpmath.SplitFeeMicroWUSD(fee, pool, shares)
		if poolCut+reserveCut != fee || poolCut < 0 || reserveCut < 0 {
			t.Fatalf("fee not conserved: fee %d pool %d reserve %d", fee, poolCut, reserveCut)
		}
		if shares == 0 && poolCut != 0 {
			t.Fatal("a first depositor could capture a pre-existing fee")
		}
		newPool := pool + poolCut
		if newPool < shares || newPool > cdpmath.MaxPoolWusdMicro ||
			newPool-shares > cdpmath.MaxPoolExcessMicroWUSD {
			t.Fatal("fee split crossed a pool bound")
		}
		if shares > 0 {
			redeem := shares/2 + 1
			if redeem > shares {
				redeem = shares
			}
			before := cdpmath.AmountForWithdraw(redeem, pool, shares)
			after := cdpmath.AmountForWithdraw(redeem, newPool, shares)
			if after < before {
				t.Fatalf("fee reduced a saver's value: %d to %d", before, after)
			}
		}
	}
}

func TestPropertySavingsRoundTripAndPostStateBounds(t *testing.T) {
	rng := propertySequence{state: 1009}
	accepted := 0
	refused := 0
	for i := 0; i < 4000; i++ {
		shares := int64(1) + rng.next()%cdpmath.MaxTotalShares
		excess := rng.next() % (cdpmath.MaxPoolExcessMicroWUSD + 1)
		pool := shares + excess
		amount := cdpmath.MinAmountMicroWUSD + rng.next()%(cdpmath.MaxAmountMicroWUSD-cdpmath.MinAmountMicroWUSD+1)
		got, ok := trySharesForDeposit(amount, pool, shares)
		if !ok {
			refused++
			continue
		}
		accepted++
		newPool := pool + amount
		newShares := shares + got
		if got <= 0 || newPool < newShares || newPool > cdpmath.MaxPoolWusdMicro ||
			newShares > cdpmath.MaxTotalShares ||
			newPool-newShares > cdpmath.MaxPoolExcessMicroWUSD {
			t.Fatal("accepted deposit crossed a post-state bound")
		}
		paid := cdpmath.AmountForWithdraw(got, newPool, newShares)
		if paid > amount {
			t.Fatalf("deposit round trip gained WUSD: paid %d on %d", paid, amount)
		}
		if newPool-paid < newShares-got {
			t.Fatal("withdrawal left the pool below shares")
		}
	}
	if accepted < 100 || refused == 0 {
		t.Fatalf("property coverage too small: %d accepted, %d refused", accepted, refused)
	}
}

func TestPropertySolventLiquidationRatioImproves(t *testing.T) {
	rng := propertySequence{state: 45000}
	checked := 0
	for i := 0; i < 4000; i++ {
		debt := int64(2_000_000) + rng.next()%98_000_000
		price := int64(1_000) + rng.next()%45_000
		targetRatioBps := int64(11_000) + rng.next()%5_000
		targetValue := debt * targetRatioBps / cdpmath.BpsScale
		collateral := (targetValue*cdpmath.MicroScale + price - 1) / price
		if collateral < cdpmath.MinCollateralUgnot || collateral > cdpmath.MaxCollateralUgnot {
			continue
		}
		value := cdpmath.CollateralValueMicroUSD(collateral, price)
		// Above 110 percent, seizing 1.10 for each 1.00 repaid strictly
		// improves the remaining ratio. At or below 110 it need not.
		if value*cdpmath.BpsScale <= debt*11_000 ||
			value*cdpmath.BpsScale >= debt*cdpmath.LiquidationThresholdBps {
			continue
		}
		repay := cdpmath.MaxRepayableMicroWUSD(debt)
		if collateralCap := cdpmath.MaxRepayForCollateralMicroWUSD(collateral, price); collateralCap < repay {
			repay = collateralCap
		}
		if repay <= 0 {
			continue
		}
		seize := cdpmath.SeizeUgnotForRepayMicroWUSD(repay, price)
		if seize <= 0 || seize > collateral {
			t.Fatal("solvent liquidation seized outside its collateral bound")
		}
		remainingValue := cdpmath.CollateralValueMicroUSD(collateral-seize, price)
		remainingDebt := debt - repay
		if remainingDebt <= 0 || remainingValue*debt <= value*remainingDebt {
			t.Fatalf("solvent liquidation did not improve ratio: before %d/%d after %d/%d",
				value, debt, remainingValue, remainingDebt)
		}
		checked++
	}
	if checked < 100 {
		t.Fatalf("too few liquidation property cases: %d", checked)
	}
}

// Fixture H is a disclosed boundary in the approved test plan, not a claim
// that every liquidation improves the remaining ratio. At 80 percent collateral
// a 50 percent close-factor liquidation leaves a 50 percent position. The
// accounting remains solvent and fully conserved, but the blanket ratio
// property in the design spec is mathematically false below 110 percent.
func TestPropertyFixtureHDeepLiquidationRatio(cur realm, t *testing.T) {
	setupV2(cur, 18000, basePrice)
	scenarioMint(cur, t, dave, 80_000_000_000, 100_000_000, "H1 mint dave")
	scenarioMint(cur, t, carol, 50_000_000_000, 60_000_000, "H1 fund liquidator")

	crashTo(cur, 1010)
	scenarioInvariants(t, "H2 crash to 80 percent")
	beforeValue := cdpmath.CollateralValueMicroUSD(CollateralOf(dave), 1010)
	beforeDebt := DebtOf(dave)
	eq(t, "H2 collateral value", beforeValue, 80_800_000)
	eq(t, "H2 debt", beforeDebt, 101_000_000)
	eq(t, "H2 ratio before", beforeValue*1000000/beforeDebt, 800_000)

	liquidateAs(cur, carol, dave, 50_500_000)
	scenarioInvariants(t, "H3 close-factor liquidation")
	afterValue := cdpmath.CollateralValueMicroUSD(CollateralOf(dave), 1010)
	afterDebt := DebtOf(dave)
	eq(t, "H3 collateral remaining", CollateralOf(dave), 25_000_000_000)
	eq(t, "H3 debt remaining", afterDebt, 50_500_000)
	eq(t, "H3 ratio after", afterValue*1000000/afterDebt, 500_000)
	eq(t, "H3 no write-off with collateral left", badDebtMicroWUSD, 0)
	if afterValue*beforeDebt >= beforeValue*afterDebt {
		t.Fatal("H3 must reproduce the disclosed ratio decrease")
	}
}
