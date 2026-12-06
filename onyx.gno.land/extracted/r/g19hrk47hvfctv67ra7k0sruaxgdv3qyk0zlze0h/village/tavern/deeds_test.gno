package tavern

// End-to-end tests of the public entry points, called the way a wallet
// transaction calls them, with real coin transfers.

import (
	"chain"
	"chain/banker"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var deedsAddr = chain.PackageAddress("gno.land/r/g19hrk47hvfctv67ra7k0sruaxgdv3qyk0zlze0h/village/tavern")

// withCoins makes the next call carry amount ugnot. IssueCoins plays the part
// of the bank transfer a real MsgCall makes. The caller must be set with
// testing.SetRealm in the test function itself: it applies to the frame
// that calls it, so it cannot live in a helper.
func withCoins(amount int64) {
	if amount > 0 {
		testing.IssueCoins(deedsAddr, chain.Coins{{Denom: "ugnot", Amount: amount}})
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: amount}})
	} else {
		testing.SetOriginSend(chain.Coins{})
	}
}

func ugnotOf(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoins(addr).AmountOf("ugnot")
}

func TestWalletFlow(cur realm, t *testing.T) {
	resetState()
	a := testutils.TestAddress("e2e-alice")
	b := testutils.TestAddress("e2e-bob")
	realmStart := ugnotOf(deedsAddr)

	// Alice claims (0,0) at 5 GNOT: 1 GNOT fee + 0.1 GNOT deposit.
	testing.SetRealm(testing.NewUserRealm(a))
	withCoins(1_100_000)
	Buy(cross(cur), 0, 0, 5_000_000)
	owner, price := PlotOwner(0, 0)
	uassert.Equal(t, a, owner)
	uassert.Equal(t, int64(5_000_000), price)

	// Bob buys at alice's price and reprices to 8 GNOT.
	testing.SetRealm(testing.NewUserRealm(b))
	withCoins(5_200_000)
	Buy(cross(cur), 0, 0, 8_000_000)
	owner, price = PlotOwner(0, 0)
	uassert.Equal(t, b, owner)
	uassert.Equal(t, int64(8_000_000), price)

	// Alice got her price and her deposit back (no blocks passed, so no tax).
	uassert.Equal(t, int64(5_100_000), ugnotOf(a))

	// Her claim fee waited until someone held a plot; it is hers to claim.
	uassert.Equal(t, int64(1_000_000), Pending(a))
	testing.SetRealm(testing.NewUserRealm(a))
	withCoins(0)
	Claim(cross(cur))
	uassert.Equal(t, int64(6_100_000), ugnotOf(a))

	// The realm keeps only bob's 0.2 GNOT deposit.
	uassert.Equal(t, int64(200_000), ugnotOf(deedsAddr)-realmStart)

	// Bob decorates, tops up, withdraws and abandons.
	testing.SetRealm(testing.NewUserRealm(b))
	withCoins(0)
	Decorate(cross(cur), 0, 0, "🐉", "Dragon Den")
	uassert.Equal(t, "Dragon Den", plots[0].Label)
	testing.SetRealm(testing.NewUserRealm(b))
	withCoins(300_000)
	TopUp(cross(cur), 0, 0)
	testing.SetRealm(testing.NewUserRealm(b))
	withCoins(0)
	Withdraw(cross(cur), 0, 0, 100_000)
	uassert.Equal(t, int64(100_000), ugnotOf(b))
	testing.SetRealm(testing.NewUserRealm(b))
	withCoins(0)
	Abandon(cross(cur), 0, 0)
	uassert.Equal(t, int64(500_000), ugnotOf(b))
	owner, _ = PlotOwner(0, 0)
	uassert.Equal(t, address(""), owner)
	uassert.Equal(t, int64(0), ugnotOf(deedsAddr)-realmStart)
}

func TestWalletErrors(cur realm, t *testing.T) {
	resetState()
	a := testutils.TestAddress("err-alice")
	b := testutils.TestAddress("err-bob")

	testing.SetRealm(testing.NewUserRealm(a))
	withCoins(500_000)
	uassert.AbortsWithMessage(t, cur, "send at least 1.1 GNOT (cost 1 GNOT + deposit 0.1 GNOT)", func() {
		Buy(cross(cur), 0, 0, 5_000_000)
	})

	testing.SetRealm(testing.NewUserRealm(a))
	withCoins(1_100_000)
	Buy(cross(cur), 0, 0, 5_000_000)

	testing.SetRealm(testing.NewUserRealm(b))
	withCoins(0)
	uassert.AbortsWithMessage(t, cur, "you do not own this plot", func() {
		SetPrice(cross(cur), 0, 0, 9_000_000)
	})

	testing.SetRealm(testing.NewUserRealm(a))
	withCoins(10)
	uassert.AbortsWithMessage(t, cur, "this action takes no coins; do not send any", func() {
		SetPrice(cross(cur), 0, 0, 9_000_000)
	})

	testing.SetRealm(testing.NewUserRealm(a))
	testing.SetOriginSend(chain.Coins{{Denom: "foo", Amount: 5}})
	uassert.AbortsWithMessage(t, cur, "only ugnot is accepted", func() {
		TopUp(cross(cur), 0, 0)
	})

	// A call coming from another realm instead of a wallet is refused.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/someone/proxy"))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, "Tavern Deeds only accepts direct calls from a user wallet", func() {
		Poke(cross(cur))
	})
}

func TestWalletTend(cur realm, t *testing.T) {
	resetState()
	a := testutils.TestAddress("tend-alice")
	testing.SetRealm(testing.NewUserRealm(a))
	withCoins(1_100_000)
	Buy(cross(cur), 4, 4, 5_000_000)

	testing.SetRealm(testing.NewUserRealm(a))
	withCoins(0)
	Tend(cross(cur), 4, 4)
	testing.SetRealm(testing.NewUserRealm(a))
	withCoins(0)
	Tend(cross(cur), 4, 4)
	uassert.Equal(t, 2, plots[4*Size+4].Tends)
	uassert.Equal(t, 3, txCount)

	testing.SetRealm(testing.NewUserRealm(a))
	withCoins(5)
	uassert.AbortsWithMessage(t, cur, "this action takes no coins; do not send any", func() {
		Tend(cross(cur), 4, 4)
	})
}
