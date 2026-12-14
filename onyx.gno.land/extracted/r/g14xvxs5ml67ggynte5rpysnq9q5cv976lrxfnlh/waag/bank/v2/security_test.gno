// Step 8 security regressions. These tests pin the edges of the frozen-feed
// gate that the happy-path suites do not reach, and prove that every refusal
// leaves the whole realm state untouched.
package bank

import (
	"testing"

	"chain"
	"chain/banker"

	"gno.land/p/g14xvxs5ml67ggynte5rpysnq9q5cv976lrxfnlh/waag/feedmath/v0"
	oracle "gno.land/r/g14xvxs5ml67ggynte5rpysnq9q5cv976lrxfnlh/waag/oracle/v1"
)

// oracleRefuses reports whether oracle.GetPrice panics right now. The call
// takes no cur realm, but it still enters another realm's package, so the
// panic crosses a realm boundary and only revive can catch it (test-mode
// only, which is fine here; production code must never catch, only gate).
func oracleRefuses() bool {
	return revive(func() { oracle.GetPrice(Asset) }) != nil
}

// drainStuckGnot sends exactly `amount` ugnot from the pool to the test dump,
// removing the leftover of a refused attached call that the test framework
// does not roll back (in production the refusal reverts with its coins).
// Like every banker helper it takes an already-crossed realm.
func drainStuckGnot(cur realm, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(poolAddr, testDump, chain.Coins{chain.NewCoin("ugnot", amount)})
}

// TestSecuritySplitFreshPairRefusesAtomically covers the one edge where the
// bank's raw freshness precheck passes and the oracle still refuses: two
// sources are fresh but disagree so wildly that no consistent subset reaches
// quorum, while the last published median has gone stale.
//
// How the state is built (all oracle behavior, proven in the oracle suite):
//   - After 300 silent blocks every source AND the median are stale, so the
//     deviation guard stands aside (ledger O23) and stores whatever arrives.
//   - kucoin submits 45000 and kraken submits 90000. Both are stored and
//     fresh; their pair culls to nothing, so no median publishes.
//   - fresh=2/3 satisfies the precheck, but GetPrice refuses on the stale
//     median. The bank must refuse with it, atomically, and heal when the
//     sources agree again.
func TestSecuritySplitFreshPairRefusesAtomically(cur realm, t *testing.T) {
	setupV2(cur, 22000, basePrice)
	scenarioMint(cur, t, bob, 1_000_000_000, 10_000_000, "S1 mint bob")

	// Snapshot everything the refusals must not touch.
	snapCollateral, snapDebt, snapPool, snapShares, snapReserveWusd,
		snapReserveGnot, snapBadDebt, snapPaused := PoolSnapshot()
	snapSupply := TotalSupply()
	snapBobDebt, snapBobCollateral := DebtOf(bob), CollateralOf(bob)
	snapPoolWusd := Token.BalanceOf(poolAddr)
	snapPoolGnot := banker.NewReadonlyBanker().GetCoin(poolAddr, "ugnot")
	snapBobWusd := BalanceOf(bob)

	checkState := func(where string) {
		postCollateral, postDebt, postPool, postShares, postReserveWusd,
			postReserveGnot, postBadDebt, postPaused := PoolSnapshot()
		if postCollateral != snapCollateral || postDebt != snapDebt ||
			postPool != snapPool || postShares != snapShares ||
			postReserveWusd != snapReserveWusd || postReserveGnot != snapReserveGnot ||
			postBadDebt != snapBadDebt || postPaused != snapPaused {
			t.Error(where + ": a refused call changed the pool snapshot")
		}
		eq(t, where+": supply", TotalSupply(), snapSupply)
		eq(t, where+": bob debt", DebtOf(bob), snapBobDebt)
		eq(t, where+": bob collateral", CollateralOf(bob), snapBobCollateral)
		eq(t, where+": bob WUSD", BalanceOf(bob), snapBobWusd)
		eq(t, where+": pool WUSD custody", Token.BalanceOf(poolAddr), snapPoolWusd)
	}
	checkCustody := func(where string) {
		eq(t, where+": pool GNOT custody",
			banker.NewReadonlyBanker().GetCoin(poolAddr, "ugnot"), snapPoolGnot)
	}

	// Walk past the 300-block staleness window: the whole feed goes stale and
	// the deviation guard stands aside (O23 self-heal window).
	testing.SetHeight(22000 + 301)
	submitAs(cur, kucoinKey, "kucoin", feedmath.Price(45000))
	submitAs(cur, krakenKey, "kraken", feedmath.Price(90000))

	// The raw precheck honestly sees two fresh sources and passes. This is the
	// disclosed edge: feedStatusText says ANSWERING here while the oracle
	// itself refuses. The refusal below is what protects the bank.
	if !feedAnswering() {
		t.Fatal("split pair should still read as fresh=2 at the precheck")
	}
	if !oracleRefuses() {
		t.Fatal("GetPrice must refuse a split fresh pair with a stale median")
	}

	// Every price-dependent entry refuses with the oracle's own message.
	// SetRealm goes in the test body, never inside the abort closure: it only
	// takes effect in the frame that calls it, and the closure crosses with
	// the test frame's cur.

	// Liquidate and RemoveCollateral take no coins, so custody stays exact.
	testing.SetRealm(testing.NewUserRealm(carol))
	mustAbortContaining(t, "liquidate during split feed", "stale", func() {
		Liquidate(cross(cur), bob, 1_000_000)
	})
	testing.SetRealm(testing.NewUserRealm(bob))
	mustAbortContaining(t, "remove during split feed", "stale", func() {
		RemoveCollateral(cross(cur), 1_000_000)
	})
	checkState("attachment-free refusals")
	checkCustody("attachment-free refusals")

	// Mint and RepayWithGNOT read the attached coins BEFORE the price gate,
	// so proving their stale refusal needs an attachment. Whatever the test
	// framework leaves of it is measured and drained below; in production a
	// refused tx reverts with its coins.
	testing.IssueCoins(poolAddr, chain.NewCoins(chain.NewCoin("ugnot", 100_000_000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 100_000_000)))
	testing.SetRealm(testing.NewUserRealm(carol))
	mustAbortContaining(t, "mint during split feed", "stale", func() {
		Mint(cross(cur), 1_000_000)
	})
	testing.SetOriginSend(nil)

	testing.IssueCoins(poolAddr, chain.NewCoins(chain.NewCoin("ugnot", 1_000_000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 1_000_000)))
	testing.SetRealm(testing.NewUserRealm(bob))
	mustAbortContaining(t, "gnot repay during split feed", "stale", func() {
		RepayWithGNOT(cross(cur))
	})
	testing.SetOriginSend(nil)

	checkState("attached refusals")
	if stuck := banker.NewReadonlyBanker().GetCoin(poolAddr, "ugnot") - snapPoolGnot; stuck > 0 {
		drainStuckGnot(cross(cur), stuck)
	}
	checkCustody("attached refusals, leftover drained")

	// Price-free exits stay open during the split feed, by design: repaying
	// debt only reduces risk and needs no oracle answer.
	repayAs(cur, bob, 1_000_000)
	eq(t, "repay works during split feed", DebtOf(bob), snapBobDebt-1_000_000)

	// Self-heal: kraken rejoins the honest price, the consistent pair
	// republishes, and the bank opens again without any admin action.
	submitAs(cur, krakenKey, "kraken", feedmath.Price(45000))
	if oracleRefuses() {
		t.Fatal("the feed must heal once two fresh sources agree")
	}
	scenarioMint(cur, t, carol, 1_000_000_000, 5_000_000, "S9 mint after heal")
	eq(t, "carol debt after heal", DebtOf(carol), 5_050_000)
	curMedian = 45000
}
