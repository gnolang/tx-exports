package lastcall

import (
	"chain"
	"strconv"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// Runs last (file order): fills the book to MaxOpenOrders with overlapping
// bids and asks from many accounts, settles it in one transaction, and checks
// that the books still balance. `gno test -v` prints the GAS of each step.
func TestStressFullBookFill(cur realm, t *testing.T) {
	// The harness resets bank balances between test functions (realm state
	// persists), so compare the held-minus-owed gap before and after.
	hg0, ha0 := Holdings()
	lg0, la0 := Liabilities()
	testing.SkipHeights(1_000_000) // past any batch an earlier test left open
	u := 0
	for OpenOrderCount() < MaxOpenOrders {
		who := testutils.TestAddress("stress" + strconv.Itoa(u))
		testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 100_000_000}})
		testing.SetOriginSend(chain.Coins{{"ugnot", 100_000_000}})
		testing.SetOriginCaller(who)
		DepositGnot(cross(cur))
		testing.SetOriginSend(nil)
		testing.SetOriginCaller(who)
		Faucet(cross(cur))
		// Each order is guarded on its own so the loop always reaches the cap.
		for i := 0; i < MaxOrdersPerUser/2; i++ {
			if OpenOrderCount() < MaxOpenOrders {
				PlaceBuy(cross(cur), int64(90+i+u), 7)
			}
			if OpenOrderCount() < MaxOpenOrders {
				PlaceSell(cross(cur), int64(95+i+u), 7)
			}
		}
		u++
	}
	uassert.Equal(t, MaxOpenOrders, OpenOrderCount())
	uassert.True(t, len(Render("")) > 0)

	// Settle in the same test function: the test harness keeps realm state
	// between test functions but resets bank balances, so the solvency check
	// is only meaningful inside one function.
	testing.SkipHeights(1_000_000)
	testing.SetOriginSend(nil)
	testing.SetOriginCaller(testutils.TestAddress("keeper"))
	Settle(cross(cur))
	_, _, _, v, ok := LastClearing()
	uassert.True(t, ok)
	uassert.True(t, v > 0, "a crossed full book must trade")
	uassert.True(t, OpenOrderCount() < MaxOpenOrders)
	lg, la := Liabilities()
	hg, ha := Holdings()
	uassert.Equal(t, hg0-lg0, hg-lg, "ugnot held-minus-owed changed across a full-book clearing")
	uassert.Equal(t, ha0-la0, ha-la, "ALE held-minus-owed changed across a full-book clearing")
}
