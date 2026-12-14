// Tests for the savings pool: first depositor, fee split with shares, share
// price that only rises from fees, rounding favors the pool, and the gates.
package bank

import (
	"testing"

	"chain"

	"gno.land/p/g14xvxs5ml67ggynte5rpysnq9q5cv976lrxfnlh/waag/cdpmath/v0"
)

func depositAs(cur realm, who address, amountMicroWUSD int64) {
	testing.SetRealm(testing.NewUserRealm(who))
	DepositWUSD(cross(cur), amountMicroWUSD)
}

func withdrawAs(cur realm, who address, shares int64) {
	testing.SetRealm(testing.NewUserRealm(who))
	WithdrawWUSD(cross(cur), shares)
}

// mintWusd gives a saver WUSD to deposit: 50,000 GNOT at $0.045 is $2,250 of
// collateral, so 1,000 WUSD is inside both the ratio and the per-user cap.
func mintWusd(cur realm, who address, amountMicroWUSD int64) {
	mintAs(cur, who, 50_000_000_000, amountMicroWUSD)
}

func TestFirstDepositAndFeeSplit(cur realm, t *testing.T) {
	setupV2(cur, 7000, basePrice)
	mintWusd(cur, bob, 500_000_000) // fee 5 WUSD all to the reserve
	eq(t, "reserve before deposit", reserveWusdMicro, 5_000_000)

	depositAs(cur, bob, 100_000_000)
	eq(t, "pool after deposit", poolWusdMicro, 100_000_000)
	eq(t, "total shares", totalShares, 100_000_000)
	eq(t, "bob shares", SaverSharesOf(bob), 100_000_000)
	eq(t, "bob savings value", SavingsBalanceOf(bob), 100_000_000)
	eq(t, "supply unchanged", TotalSupply(), totalDebtMicroWUSD)

	// A mint now splits its fee 90/10: 1 WUSD fee -> 0.9 pool, 0.1 reserve.
	mintWusd(cur, carol, 100_000_000)
	eq(t, "reserve after split", reserveWusdMicro, 5_100_000)
	eq(t, "pool after split", poolWusdMicro, 100_900_000)
	if SavingsBalanceOf(bob) <= 100_000_000 {
		t.Errorf("share price did not rise from the fee: %d", SavingsBalanceOf(bob))
	}
	eq(t, "supply still equals debt", TotalSupply(), totalDebtMicroWUSD)
}

func TestWithdrawPartialAndFull(cur realm, t *testing.T) {
	setupV2(cur, 7500, basePrice)
	mintWusd(cur, bob, 500_000_000)
	mintWusd(cur, carol, 100_000_000) // pool 0.9 WUSD, but bob has not deposited yet
	depositAs(cur, bob, 100_000_000)
	mintWusd(cur, dave, 100_000_000) // pool +0.9 = 100.9, shares 100

	before := BalanceOf(bob)
	withdrawAs(cur, bob, 40_000_000)
	wantPartial := int64(40_360_000) // floor(40 * 100.9 / 100)
	eq(t, "partial withdrawal", BalanceOf(bob)-before, wantPartial)
	eq(t, "pool after partial", poolWusdMicro, 100_900_000-wantPartial)
	eq(t, "bob shares after partial", SaverSharesOf(bob), 60_000_000)

	withdrawAs(cur, bob, 60_000_000)
	eq(t, "bob savings after full exit", SaverSharesOf(bob), 0)
	eq(t, "pool after full exit", poolWusdMicro, 0)
	eq(t, "total shares after full exit", totalShares, 0)
	eq(t, "supply still equals debt", TotalSupply(), totalDebtMicroWUSD)
}

func TestSecondDepositorRoundingFavorsPool(cur realm, t *testing.T) {
	setupV2(cur, 8000, basePrice)
	mintWusd(cur, bob, 500_000_000)
	depositAs(cur, bob, 100_000_000)
	mintWusd(cur, carol, 100_000_000) // pool 100.9, shares 100

	depositAs(cur, carol, 50_000_000)
	if SaverSharesOf(carol) >= 50_000_000 {
		t.Errorf("second depositor captured the fee excess: %d shares", SaverSharesOf(carol))
	}
	if SaverSharesOf(carol) <= 0 {
		t.Errorf("second depositor got no shares")
	}
	poolBefore := poolWusdMicro
	sharesBefore := totalShares
	value := SavingsBalanceOf(carol)
	if value != cdpmath.AmountForWithdraw(SaverSharesOf(carol), poolBefore, sharesBefore) {
		t.Errorf("savings preview disagrees with the share math")
	}
	if value > 50_000_000 {
		t.Errorf("round trip gained money: %d > 50 WUSD", value)
	}
}

func TestDepositCannotCrossPoolExcessCap(cur realm, t *testing.T) {
	setupV2(cur, 8250, basePrice)

	// This is a legal pre-state at the excess cap. The one-WUSD deposit would
	// mint 0.5 shares and leave 0.5 WUSD of new rounding excess above the cap.
	poolWusdMicro = 2_000_000_000
	totalShares = 1_000_000_000
	setSaverShares(carol, totalShares)
	mintWusd(cur, bob, 1_000_000) // at the cap, its whole fee goes to reserve
	balanceBefore := BalanceOf(bob)

	testing.SetRealm(testing.NewUserRealm(bob))
	mustAbortContaining(t, "deposit above pool excess cap", "pool excess cap", func() {
		DepositWUSD(cross(cur), 1_000_000)
	})
	eq(t, "refused deposit did not move WUSD", BalanceOf(bob), balanceBefore)
	eq(t, "refused deposit did not change pool", poolWusdMicro, 2_000_000_000)
	eq(t, "refused deposit did not change shares", totalShares, 1_000_000_000)
}

func TestFirstDepositorCannotCapturePreExistingPool(cur realm, t *testing.T) {
	setupV2(cur, 8500, basePrice)
	// No path can create this state (fees go to the reserve while no shares
	// exist), but the defensive rule must still hold if it ever appears.
	poolWusdMicro = 1_000_000
	mintWusd(cur, bob, 500_000_000)
	depositAs(cur, bob, 10_000_000)

	eq(t, "pre-existing pool moved to reserve", reserveWusdMicro, 5_000_000+1_000_000)
	eq(t, "pool is just the deposit", poolWusdMicro, 10_000_000)
	eq(t, "shares equal the deposit", SaverSharesOf(bob), 10_000_000)
}

func TestSavingsOpenWhilePausedAndFrozen(cur realm, t *testing.T) {
	setupV2(cur, 9000, basePrice)
	mintWusd(cur, bob, 500_000_000)

	pauseAs(cur, alice, true)
	depositAs(cur, bob, 100_000_000)
	eq(t, "deposit while paused", SaverSharesOf(bob), 100_000_000)
	withdrawAs(cur, bob, 40_000_000)
	eq(t, "withdraw while paused", SaverSharesOf(bob), 60_000_000)

	testing.SetHeight(9301) // frozen
	depositAs(cur, bob, 10_000_000)
	if SaverSharesOf(bob) <= 60_000_000 {
		t.Errorf("deposit while frozen did not mint shares")
	}
	before := SaverSharesOf(bob)
	withdrawAs(cur, bob, 10_000_000)
	if SaverSharesOf(bob) != before-10_000_000 {
		t.Errorf("withdraw while frozen did not burn shares")
	}
	pauseAs(cur, alice, false)
}

func TestWithdrawRefusals(cur realm, t *testing.T) {
	setupV2(cur, 9500, basePrice)
	mintWusd(cur, bob, 500_000_000)
	depositAs(cur, bob, 100_000_000)

	testing.SetRealm(testing.NewUserRealm(bob))
	mustAbortContaining(t, "withdraw zero", "must be positive", func() {
		WithdrawWUSD(cross(cur), 0)
	})
	testing.SetRealm(testing.NewUserRealm(bob))
	mustAbortContaining(t, "withdraw negative", "must be positive", func() {
		WithdrawWUSD(cross(cur), -1)
	})
	testing.SetRealm(testing.NewUserRealm(bob))
	mustAbortContaining(t, "withdraw more shares than held", "more shares", func() {
		WithdrawWUSD(cross(cur), 100_000_001)
	})
	testing.SetRealm(testing.NewUserRealm(carol))
	mustAbortContaining(t, "withdraw someone else's shares", "more shares", func() {
		WithdrawWUSD(cross(cur), 1)
	})

	foreign := testing.NewCodeRealm("gno.land/r/demo/defi/foo20")
	testing.SetRealm(foreign)
	mustAbortContaining(t, "deposit via realm", "direct user call", func() {
		DepositWUSD(cross(cur), 1_000_000)
	})
	testing.SetRealm(foreign)
	mustAbortContaining(t, "withdraw via realm", "direct user call", func() {
		WithdrawWUSD(cross(cur), 1)
	})

	testing.IssueCoins(poolAddr, chain.NewCoins(chain.NewCoin("ugnot", 1_000_000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 1_000_000)))
	testing.SetRealm(testing.NewUserRealm(bob))
	mustAbortContaining(t, "deposit with attached coins", "takes no coins", func() {
		DepositWUSD(cross(cur), 1_000_000)
	})
	testing.SetOriginSend(nil)
}
