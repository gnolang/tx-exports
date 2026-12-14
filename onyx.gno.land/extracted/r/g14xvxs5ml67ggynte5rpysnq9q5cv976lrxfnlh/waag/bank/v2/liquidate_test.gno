// Tests for liquidation: threshold, close factor, collateral cap, penalty,
// pause and frozen gates, self-liquidation, and bad debt with reserve
// absorption.
package bank

import (
	"strings"
	"testing"

	"chain"
	"chain/banker"

	"gno.land/p/g14xvxs5ml67ggynte5rpysnq9q5cv976lrxfnlh/waag/cdpmath/v0"
	"gno.land/p/g14xvxs5ml67ggynte5rpysnq9q5cv976lrxfnlh/waag/feedmath/v0"
)

func liquidateAs(cur realm, who, borrower address, repayMicroWUSD int64) {
	testing.SetRealm(testing.NewUserRealm(who))
	Liquidate(cross(cur), borrower, repayMicroWUSD)
}

// crashTo walks the price down to target from wherever the previous test left
// it and keeps it fresh at the current height.
func crashTo(cur realm, target feedmath.Price) {
	movePrice(cur, target)
}

func TestLiquidateHealthyRefusedAndBelowThreshold(cur realm, t *testing.T) {
	setupV2(cur, 10000, basePrice)
	mintAs(cur, bob, 100_000_000, 1_000_000)       // 100 GNOT, debt 1.01
	mintAs(cur, carol, 10_000_000_000, 10_000_000) // 10,000 GNOT, debt 10.1

	mustAbortContaining(t, "liquidate a healthy position", "healthy", func() {
		liquidateAs(cur, carol, bob, 1)
	})

	crashTo(cur, 16000)
	if !cdpmath.IsLiquidatable(CollateralOf(bob), 16000, DebtOf(bob)) {
		t.Fatalf("bob should be liquidatable at 0.016")
	}
	carolBefore := banker.NewReadonlyBanker().GetCoin(carol, "ugnot")
	liquidateAs(cur, carol, bob, 505_000) // 50 percent of 1.01

	eq(t, "bob debt after liquidation", DebtOf(bob), 505_000)
	eq(t, "bob collateral after liquidation", CollateralOf(bob), 65_281_250)
	eq(t, "carol WUSD after liquidation", BalanceOf(carol), 10_000_000-505_000)
	eq(t, "carol GNOT after liquidation",
		banker.NewReadonlyBanker().GetCoin(carol, "ugnot")-carolBefore, 34_718_750)
	eq(t, "supply equals debt", TotalSupply(), totalDebtMicroWUSD)

	// The remaining position is above 160 percent: 65.28125 GNOT * 0.016 =
	// $1.0445 against $0.505 of debt.
	if cdpmath.IsLiquidatable(CollateralOf(bob), 16000, DebtOf(bob)) {
		t.Errorf("the remaining position should be healthy")
	}
}

func TestLiquidateCloseFactorCap(cur realm, t *testing.T) {
	setupV2(cur, 10500, basePrice)
	mintAs(cur, bob, 100_000_000, 1_000_000)
	mintAs(cur, carol, 10_000_000_000, 10_000_000)
	crashTo(cur, 16000)

	mustAbortContaining(t, "one micro above the close factor", "liquidation cap", func() {
		liquidateAs(cur, carol, bob, 505_001)
	})
	mustAbortContaining(t, "full debt in one call", "liquidation cap", func() {
		liquidateAs(cur, carol, bob, DebtOf(bob))
	})
	eq(t, "bob debt unchanged", DebtOf(bob), 1_010_000)

	// Self-liquidation is allowed on purpose.
	liquidateAs(cur, bob, bob, 100_000)
	eq(t, "bob debt after self-liquidation", DebtOf(bob), 910_000)
}

func TestLiquidateGates(cur realm, t *testing.T) {
	setupV2(cur, 11000, basePrice)
	mintAs(cur, bob, 100_000_000, 1_000_000)
	mintAs(cur, carol, 10_000_000_000, 10_000_000)
	crashTo(cur, 16000)

	pauseAs(cur, alice, true)
	mustAbortContaining(t, "liquidate while paused", "paused", func() {
		liquidateAs(cur, carol, bob, 505_000)
	})
	pauseAs(cur, alice, false)

	testing.SetHeight(11301) // frozen
	mustAbortContaining(t, "liquidate while frozen", "frozen", func() {
		liquidateAs(cur, carol, bob, 505_000)
	})

	// Refresh at a new height, then the same call succeeds.
	testing.SetHeight(11400)
	movePrice(cur, 16000)
	liquidateAs(cur, carol, bob, 505_000)
	eq(t, "bob debt after gates", DebtOf(bob), 505_000)
}

func TestLiquidateBadDebtAndReserveAbsorption(cur realm, t *testing.T) {
	setupV2(cur, 12000, basePrice)
	mintAs(cur, dave, 1_000_000_000, 10_000_000)     // 1,000 GNOT, debt 10.1, fee 0.1
	mintAs(cur, carol, 250_000_000_000, 100_000_000) // 250,000 GNOT, debt 101, fee 1
	eq(t, "reserve before crash", reserveWusdMicro, 1_100_000)

	crashTo(cur, 1000) // dave's $1 of collateral against $10.1 of debt
	if !cdpmath.IsLiquidatable(CollateralOf(dave), 1000, DebtOf(dave)) {
		t.Fatalf("dave should be liquidatable at 0.001")
	}
	if cdpmath.IsLiquidatable(CollateralOf(carol), 1000, DebtOf(carol)) {
		t.Fatalf("carol should still be healthy at 0.001")
	}

	carolBefore := banker.NewReadonlyBanker().GetCoin(carol, "ugnot")
	liquidateAs(cur, carol, dave, 909_090) // the collateral cap, below the close factor
	eq(t, "dave debt after write-off", DebtOf(dave), 0)
	eq(t, "dave collateral after write-off", CollateralOf(dave), 0)
	if getPosition(dave) != nil {
		t.Errorf("written-off position still exists")
	}
	eq(t, "carol GNOT seized",
		banker.NewReadonlyBanker().GetCoin(carol, "ugnot")-carolBefore, 999_999_000)
	eq(t, "dust to reserve", reserveGnotUgnot, 1_000)
	eq(t, "reserve WUSD absorbed", reserveWusdMicro, 0)
	eq(t, "bad debt uncovered", badDebtMicroWUSD, 8_090_910)
	eq(t, "carol debt remains", totalDebtMicroWUSD, 101_000_000)
	eq(t, "supply equals debt plus bad debt", TotalSupply(), totalDebtMicroWUSD+badDebtMicroWUSD)
	eq(t, "total collateral is carol's", totalCollateralUgnot, 250_000_000_000)

	page := ""
	mustNotPanic(t, "render after bad debt", func() { page = Render("") })
	if !strings.Contains(page, "bad debt:          8.090910 WUSD") {
		t.Errorf("dashboard does not show the bad debt line")
	}
}

func TestLiquidateInputsAndCallers(cur realm, t *testing.T) {
	setupV2(cur, 12500, basePrice)
	mintAs(cur, bob, 100_000_000, 1_000_000)
	mintAs(cur, carol, 10_000_000_000, 10_000_000)
	crashTo(cur, 16000)

	testing.SetRealm(testing.NewUserRealm(carol))
	mustAbortContaining(t, "liquidate zero", "must be positive", func() {
		Liquidate(cross(cur), bob, 0)
	})
	testing.SetRealm(testing.NewUserRealm(carol))
	mustAbortContaining(t, "liquidate a debt-free address", "no open debt", func() {
		Liquidate(cross(cur), erin, 1_000_000)
	})

	foreign := testing.NewCodeRealm("gno.land/r/demo/defi/foo20")
	testing.SetRealm(foreign)
	mustAbortContaining(t, "liquidate via realm", "direct user call", func() {
		Liquidate(cross(cur), bob, 505_000)
	})

	testing.IssueCoins(poolAddr, chain.NewCoins(chain.NewCoin("ugnot", 1_000_000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 1_000_000)))
	testing.SetRealm(testing.NewUserRealm(carol))
	mustAbortContaining(t, "liquidate with attached coins", "takes no coins", func() {
		Liquidate(cross(cur), bob, 505_000)
	})
	testing.SetOriginSend(nil)

	// The price ceiling is enforced before any math: a price above $10,000 is
	// not a number the bank will use. The oracle's own guard is lower, so this
	// is a pure-math check, exercised through cdpmath directly.
	if !didPanicCheck(func() { cdpmath.MustValidPrice(cdpmath.MaxPriceMicroUSD + 1) }) {
		t.Errorf("price ceiling did not panic")
	}
}

func didPanicCheck(fn func()) (did bool) {
	defer func() {
		if recover() != nil {
			did = true
		}
	}()
	fn()
	return false
}
