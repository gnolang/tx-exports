// Step 7: the whole pause matrix in one test. The one owner key stops new
// risk (mint, collateral removal, liquidation) and nothing else: WUSD repay,
// add collateral, savings deposit and withdrawal and repay-in-GNOT with a
// fresh price all stay open.
package bank

import (
	"testing"

	"chain"
	"chain/banker"
)

func TestPauseMatrix(cur realm, t *testing.T) {
	setupV2(cur, 13000, basePrice)
	mintAs(cur, bob, 1_000_000_000, 10_000_000)  // debt 10.1, fee 0.1
	mintAs(cur, carol, 1_000_000_000, 1_000_000) // a liquidator with WUSD

	// Bob becomes a saver before the pause so there are shares to withdraw.
	depositAs(cur, bob, 1_000_000)

	pauseAs(cur, alice, true)
	if !Paused() {
		t.Fatal("the owner pause did not set the flag")
	}

	// New risk is refused: mint, removal and liquidation.
	testing.IssueCoins(poolAddr, chain.NewCoins(chain.NewCoin("ugnot", 10_000_000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 10_000_000)))
	testing.SetRealm(testing.NewUserRealm(bob))
	mustAbortContaining(t, "mint while paused", "paused", func() {
		Mint(cross(cur), 1_000_000)
	})
	testing.SetOriginSend(nil)
	mustAbortContaining(t, "remove while paused", "paused", func() {
		removeAs(cur, bob, 1_000_000)
	})
	mustAbortContaining(t, "liquidate while paused", "paused", func() {
		liquidateAs(cur, carol, bob, 1)
	})

	// Exits and savings stay open.
	repayAs(cur, bob, 100_000)
	eq(t, "debt after paused WUSD repay", DebtOf(bob), 10_000_000)
	addCollateralAs(cur, bob, 10_000_000)
	eq(t, "collateral after paused add", CollateralOf(bob), 1_010_000_000)
	depositAs(cur, bob, 1_000_000)
	withdrawAs(cur, bob, 40_000)
	eq(t, "shares after paused deposit and withdraw", SaverSharesOf(bob), 1_960_000)

	// Repay-in-GNOT is an exit but needs a fresh price. It is open while
	// paused: 1 GNOT at 0.045 pays 0.045 WUSD from the reserve.
	repayGnotAs(cur, bob, 1_000_000)
	eq(t, "debt after paused GNOT repay", DebtOf(bob), 9_955_000)
	eq(t, "reserve WUSD after paused GNOT repay", reserveWusdMicro, 65_000)

	pauseAs(cur, alice, false)
	if Paused() {
		t.Fatal("the owner unpause did not clear the flag")
	}

	// Frozen feed: GNOT repay is refused, WUSD repay is still open.
	testing.SetHeight(13301)
	mustAbortContaining(t, "GNOT repay while frozen", "frozen", func() {
		repayGnotAs(cur, bob, 1_000_000)
	})
	testing.SetOriginSend(nil)
	repayAs(cur, bob, 45_000)
	eq(t, "debt after frozen WUSD repay", DebtOf(bob), 9_910_000)
}

func TestPauseDoesNotTouchMoneyOrParameters(cur realm, t *testing.T) {
	setupV2(cur, 14500, basePrice)
	mintAs(cur, bob, 100_000_000, 1_000_000)
	mintAs(cur, carol, 1_000_000_000, 1_000_000)
	depositAs(cur, bob, 1_000_000)
	if Admin() != alice {
		t.Errorf("pause key: got %s, want %s", Admin(), alice)
	}

	supply := TotalSupply()
	debt := totalDebtMicroWUSD
	collateral := totalCollateralUgnot
	reserve := reserveWusdMicro
	pool := poolWusdMicro
	shares := totalShares

	pauseAs(cur, alice, true)
	pauseAs(cur, alice, true) // already paused: a no-op, not an error
	if !Paused() {
		t.Fatal("double pause cleared the flag")
	}
	eq(t, "supply across pause", TotalSupply(), supply)
	eq(t, "debt across pause", totalDebtMicroWUSD, debt)
	eq(t, "collateral across pause", totalCollateralUgnot, collateral)
	eq(t, "reserve across pause", reserveWusdMicro, reserve)
	eq(t, "pool across pause", poolWusdMicro, pool)
	eq(t, "shares across pause", totalShares, shares)

	pauseAs(cur, alice, false)
	pauseAs(cur, alice, false)
	if Paused() {
		t.Fatal("double unpause set the flag")
	}
	eq(t, "supply across unpause", TotalSupply(), supply)
	eq(t, "debt across unpause", totalDebtMicroWUSD, debt)
}

// Step 8: Pause takes no coins. Like every coin-free entry, a mistaken
// attachment reverts instead of becoming an orphaned donation that the
// custody reconciliation would have to explain.
func TestPauseRefusesAttachedCoins(cur realm, t *testing.T) {
	setupV2(cur, 15000, basePrice) // setupV2 drains the pool, so zero is the baseline

	testing.IssueCoins(poolAddr, chain.NewCoins(chain.NewCoin("ugnot", 1_000_000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 1_000_000)))
	testing.SetRealm(testing.NewUserRealm(alice))
	mustAbortContaining(t, "pause with attached coins", "takes no coins", func() {
		Pause(cross(cur), true)
	})
	testing.SetOriginSend(nil)

	if Paused() {
		t.Error("the refused pause set the flag")
	}
	// In production the refusal reverts with its attachment; the test
	// framework may leave it delivered, so measure and drain it.
	if stuck := banker.NewReadonlyBanker().GetCoin(poolAddr, "ugnot"); stuck > 0 {
		drainStuckGnot(cross(cur), stuck)
	}
	eq(t, "pool GNOT after the refused pause",
		banker.NewReadonlyBanker().GetCoin(poolAddr, "ugnot"), 0)
}
