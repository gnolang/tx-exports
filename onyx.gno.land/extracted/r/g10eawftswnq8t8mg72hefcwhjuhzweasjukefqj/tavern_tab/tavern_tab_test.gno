// Tests for tavern_tab. Run from a gno.land root (see scripts/test.sh):
// the realm is copied to examples/gno.land/r/<deployer>/tavern_tab
// inside a clone of github.com/gnolang/gno, then `gno test` runs here.
//
// Testing rule learned the hard way (probed 11 Dec 2026):
// testing.SetRealm/SetOriginSend only affect crossing calls made while
// the frame that set them is still live. A helper that sets the context
// and RETURNS loses the override — the next call then sees the realm
// package as caller and requireUser panics. So: action helpers below
// set the context AND make the crossing call in the same frame, and
// panic assertions set the context inline in the test body right
// before uassert.AbortsWithMessage (the canonical atomicswap pattern).
package tavern_tab

import (
	"chain"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var pkgAddr = chain.PackageAddress("gno.land/r/g10eawftswnq8t8mg72hefcwhjuhzweasjukefqj/tavern_tab")

var (
	alice   = testutils.TestAddress("alice")
	bob     = testutils.TestAddress("bob")
	barkeep = testutils.TestAddress("barkeep")
)

func resetTestState() {
	tabs = avl.Tree{}
	players = nil
	toasts = nil
	cheer = 0
	happyUntil = 0
	drinksServed = 0
	roundsBought = 0
	tipsTotal = 0
	earnings = 0
	creator = barkeep
	testing.SetHeight(1000)
}

// fund gives the realm n ugnot so payouts (settle/withdraw) can move
// real test coins.
func fund(n int64) {
	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: "ugnot", Amount: n}})
}

// --- Action helpers: set the caller context AND make the crossing
// --- call in this same frame (see the header note).

func openTabAs(cur realm, addr address) {
	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(addr))
	OpenTab(cross(cur))
}

func topUpAs(cur realm, addr address, n int64) {
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: n}})
	testing.SetRealm(testing.NewUserRealm(addr))
	TopUp(cross(cur))
}

func orderAs(cur realm, addr address, drink int) int64 {
	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(addr))
	return Order(cross(cur), drink)
}

func buyRoundAs(cur realm, addr address, drink int, toast string) int64 {
	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(addr))
	return BuyRound(cross(cur), drink, toast)
}

func settleAs(cur realm, addr address) int64 {
	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(addr))
	return SettleTab(cross(cur))
}

func tipAs(cur realm, addr address, n int64) {
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: n}})
	testing.SetRealm(testing.NewUserRealm(addr))
	TipBarkeep(cross(cur))
}

func withdrawAs(cur realm, addr address) int64 {
	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(addr))
	return WithdrawEarnings(cross(cur))
}

// openAndFund opens a tab for addr and tops it up with n ugnot.
func openAndFund(cur realm, addr address, n int64) {
	openTabAs(cur, addr)
	topUpAs(cur, addr, n)
}

func TestOpenTab(cur realm, t *testing.T) {
	defer resetTestState()
	resetTestState()

	// No tab before opening.
	bal, dr, ro, reg := GetTab(cross(cur), alice)
	uassert.Equal(t, int64(0), bal)
	uassert.Equal(t, 0, dr)
	uassert.Equal(t, 0, ro)
	uassert.False(t, reg)

	openTabAs(cur, alice)
	bal, _, _, _ = GetTab(cross(cur), alice)
	uassert.Equal(t, int64(0), bal)
	open, _, _, _, _ := GetStats(cross(cur))
	uassert.Equal(t, 1, open)

	// Double-open panics.
	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "tab already open", func() {
		OpenTab(cross(cur))
	})
}

func TestTopUp(cur realm, t *testing.T) {
	defer resetTestState()
	resetTestState()

	// No tab yet: panics.
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 100000}})
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "no open tab — call OpenTab first", func() {
		TopUp(cross(cur))
	})

	openTabAs(cur, alice)

	// Below minimum panics.
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 49999}})
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "minimum top-up is 50000ugnot", func() {
		TopUp(cross(cur))
	})

	// Wrong denom panics.
	testing.SetOriginSend(chain.Coins{{Denom: "gnot", Amount: 100000}})
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "send ugnot only", func() {
		TopUp(cross(cur))
	})

	// Exact top-up lands.
	topUpAs(cur, alice, 1000000)
	bal, _, _, _ := GetTab(cross(cur), alice)
	uassert.Equal(t, int64(1000000), bal)

	// Top-ups accumulate.
	topUpAs(cur, alice, 500000)
	bal, _, _, _ = GetTab(cross(cur), alice)
	uassert.Equal(t, int64(1500000), bal)
}

func TestOrderPrices(cur realm, t *testing.T) {
	defer resetTestState()
	resetTestState()
	openAndFund(cur, alice, 5000000)

	uassert.Equal(t, int64(100000), orderAs(cur, alice, DrinkAle))
	uassert.Equal(t, int64(250000), orderAs(cur, alice, DrinkMead))
	uassert.Equal(t, int64(400000), orderAs(cur, alice, DrinkStout))
	uassert.Equal(t, int64(1000000), orderAs(cur, alice, DrinkReserve))

	bal, drinks, _, _ := GetTab(cross(cur), alice)
	uassert.Equal(t, int64(5000000-1750000), bal)
	uassert.Equal(t, 4, drinks)
	_, served, _, _, _ := GetStats(cross(cur))
	uassert.Equal(t, 4, served)

	// Unknown drink panics.
	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "unknown drink", func() {
		Order(cross(cur), 99)
	})

	// Insufficient balance panics: drain the tab, then order.
	orderAs(cur, alice, DrinkReserve)
	orderAs(cur, alice, DrinkReserve)
	orderAs(cur, alice, DrinkReserve)
	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "insufficient tab balance — top up first", func() {
		Order(cross(cur), DrinkReserve)
	})
}

func TestHappyHour(cur realm, t *testing.T) {
	defer resetTestState()
	resetTestState()
	openAndFund(cur, alice, 10000000)

	// 9 ales: cheer 9, no Happy Hour yet.
	for i := 0; i < 9; i++ {
		uassert.Equal(t, int64(100000), orderAs(cur, alice, DrinkAle))
	}
	c, _, active := GetCheer(cross(cur))
	uassert.Equal(t, 9, c)
	uassert.False(t, active)

	// 10th ale triggers Happy Hour (price still full — it is charged
	// before the cheer lands).
	uassert.Equal(t, int64(100000), orderAs(cur, alice, DrinkAle))
	c, until, active := GetCheer(cross(cur))
	uassert.Equal(t, 0, c)
	uassert.Equal(t, int64(1050), until)
	uassert.True(t, active)

	// During Happy Hour, Ale is half price.
	uassert.Equal(t, int64(50000), orderAs(cur, alice, DrinkAle))
	uassert.Equal(t, int64(125000), orderAs(cur, alice, DrinkMead))

	// After expiry (block 1050), full price again.
	testing.SetHeight(1050)
	uassert.False(t, IsHappyHour(cross(cur)))
	uassert.Equal(t, int64(100000), orderAs(cur, alice, DrinkAle))
}

func TestBuyRound(cur realm, t *testing.T) {
	defer resetTestState()
	resetTestState()
	openAndFund(cur, alice, 5000000)
	openAndFund(cur, bob, 5000000)

	// Alice buys a round of Ale for the table: 2 tabs x 100,000.
	cost := buyRoundAs(cur, alice, DrinkAle, "For the tavern!")
	uassert.Equal(t, int64(200000), cost)

	aBal, aDrinks, aRounds, _ := GetTab(cross(cur), alice)
	uassert.Equal(t, int64(4800000), aBal)
	uassert.Equal(t, 1, aDrinks)
	uassert.Equal(t, 2, aRounds)
	_, bDrinks, bRounds, _ := GetTab(cross(cur), bob)
	uassert.Equal(t, 1, bDrinks)
	uassert.Equal(t, 0, bRounds)

	_, served, rounds, _, earn := GetStats(cross(cur))
	uassert.Equal(t, 2, served)
	uassert.Equal(t, 1, rounds)
	uassert.Equal(t, int64(200000), earn)

	// Toast is on the board.
	ts := Toasts(cross(cur))
	uassert.Equal(t, 1, len(ts))
	uassert.True(t, strings.Contains(ts[0], "For the tavern!"))
	uassert.True(t, strings.Contains(ts[0], alice.String()))

	// Cheer rose by 2 (one per drink served).
	c, _, _ := GetCheer(cross(cur))
	uassert.Equal(t, 2, c)
}

func TestBuyRoundNeedsCompany(cur realm, t *testing.T) {
	defer resetTestState()
	resetTestState()
	openAndFund(cur, alice, 5000000)

	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "no one else at the table — wait for another tab", func() {
		BuyRound(cross(cur), DrinkAle, "")
	})
}

func TestBuyRoundGuards(cur realm, t *testing.T) {
	defer resetTestState()
	resetTestState()
	openAndFund(cur, alice, 5000000)
	openAndFund(cur, bob, 100000)

	// Toast too long panics (141 chars).
	long := "x"
	for i := 0; i < 140; i++ {
		long += "x"
	}
	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "toast too long (max 140 chars)", func() {
		BuyRound(cross(cur), DrinkAle, long)
	})

	// Bob cannot afford a round of Reserve (2 x 1,000,000).
	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "insufficient tab balance for a round", func() {
		BuyRound(cross(cur), DrinkReserve, "")
	})

	// Unknown drink panics.
	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "unknown drink", func() {
		BuyRound(cross(cur), 99, "")
	})
}

func TestRegular(cur realm, t *testing.T) {
	defer resetTestState()
	resetTestState()
	openAndFund(cur, alice, 10000000)
	openAndFund(cur, bob, 10000000)

	// 3 rounds of Ale = 6 round points -> Regular.
	for i := 0; i < 3; i++ {
		buyRoundAs(cur, alice, DrinkAle, "")
	}
	_, _, rounds, regular := GetTab(cross(cur), alice)
	uassert.Equal(t, 6, rounds)
	uassert.True(t, regular)

	// Regular discount: Ale 100,000 -> 90,000.
	uassert.Equal(t, int64(90000), orderAs(cur, alice, DrinkAle))

	// Stacking: push cheer to 10 for Happy Hour, then Ale is
	// 100,000 / 2 * 9/10 = 45,000.
	// Cheer is 6 (3 rounds x 2 drinks) + 1 (the discounted order) = 7.
	// Three more orders: 8, 9, 10 -> Happy Hour triggers on the 3rd.
	orderAs(cur, alice, DrinkAle)
	orderAs(cur, alice, DrinkAle)
	orderAs(cur, alice, DrinkAle)
	uassert.True(t, IsHappyHour(cross(cur)))
	uassert.Equal(t, int64(45000), orderAs(cur, alice, DrinkAle))
}

func TestSettleTab(cur realm, t *testing.T) {
	defer resetTestState()
	resetTestState()
	fund(100000000)
	openAndFund(cur, alice, 1000000)
	openAndFund(cur, bob, 500000)

	orderAs(cur, alice, DrinkAle) // -100,000 -> balance 900,000
	refund := settleAs(cur, alice)
	uassert.Equal(t, int64(900000), refund)

	// Tab is closed: zeros, and one fewer open tab.
	bal, _, _, _ := GetTab(cross(cur), alice)
	uassert.Equal(t, int64(0), bal)
	open, _, _, _, _ := GetStats(cross(cur))
	uassert.Equal(t, 1, open)

	// Settling a closed tab panics.
	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "no open tab — call OpenTab first", func() {
		SettleTab(cross(cur))
	})

	// Bob's tab is untouched.
	bBal, _, _, _ := GetTab(cross(cur), bob)
	uassert.Equal(t, int64(500000), bBal)
}

func TestTipAndWithdraw(cur realm, t *testing.T) {
	defer resetTestState()
	resetTestState()
	fund(100000000)
	openAndFund(cur, alice, 1000000)

	// Tip below minimum panics.
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 999}})
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "minimum tip is 1000ugnot", func() {
		TipBarkeep(cross(cur))
	})

	// Tip lands: tips + earnings.
	tipAs(cur, alice, 50000)
	_, _, _, tips, earn := GetStats(cross(cur))
	uassert.Equal(t, int64(50000), tips)
	uassert.Equal(t, int64(50000), earn)

	// Only the barkeep withdraws.
	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "only the barkeep can withdraw earnings", func() {
		WithdrawEarnings(cross(cur))
	})

	// Barkeep withdraws exactly the earnings; earnings reset.
	got := withdrawAs(cur, barkeep)
	uassert.Equal(t, int64(50000), got)
	_, _, _, _, earn = GetStats(cross(cur))
	uassert.Equal(t, int64(0), earn)

	// Second withdraw returns 0.
	got = withdrawAs(cur, barkeep)
	uassert.Equal(t, int64(0), got)
}

func TestMultiPlayerIsolation(cur realm, t *testing.T) {
	defer resetTestState()
	resetTestState()
	openAndFund(cur, alice, 1000000)
	openAndFund(cur, bob, 2000000)

	orderAs(cur, alice, DrinkAle)
	orderAs(cur, bob, DrinkReserve)

	aBal, aDrinks, _, _ := GetTab(cross(cur), alice)
	uassert.Equal(t, int64(900000), aBal)
	uassert.Equal(t, 1, aDrinks)
	bBal, bDrinks, _, _ := GetTab(cross(cur), bob)
	uassert.Equal(t, int64(1000000), bBal)
	uassert.Equal(t, 1, bDrinks)
}

func TestTopRegulars(cur realm, t *testing.T) {
	defer resetTestState()
	resetTestState()
	openAndFund(cur, alice, 10000000)
	openAndFund(cur, bob, 10000000)

	buyRoundAs(cur, alice, DrinkAle, "")
	buyRoundAs(cur, alice, DrinkAle, "")
	buyRoundAs(cur, bob, DrinkAle, "")

	// Alice: 2 rounds x 2 served = 4 points. Bob: 1 round x 2 = 2.
	top := TopRegulars(cross(cur))
	uassert.Equal(t, 2, len(top))
	uassert.True(t, strings.Contains(top[0], alice.String()))
	uassert.True(t, strings.Contains(top[1], bob.String()))

	// Drinks: alice 3 (2 rounds she bought + bob's round), bob 3
	// (alice's 2 rounds + his own). Both tie at 3.
	drinkers := TopDrinkers(cross(cur))
	uassert.Equal(t, 2, len(drinkers))
}

func TestRender(cur realm, t *testing.T) {
	defer resetTestState()
	resetTestState()
	openAndFund(cur, alice, 1000000)

	home := Render("")
	uassert.True(t, strings.Contains(home, "Rounds & Regulars"))
	uassert.True(t, strings.Contains(home, "Ale"))
	uassert.True(t, strings.Contains(home, "Cheer: 0/10"))

	tabs := Render("/tabs")
	uassert.True(t, strings.Contains(tabs, alice.String()))
	uassert.True(t, strings.Contains(tabs, "1000000"))

	// After an order, the board shows cheer 1.
	orderAs(cur, alice, DrinkAle)
	home = Render("")
	uassert.True(t, strings.Contains(home, "Cheer: 1/10"))
}

func TestMenuGetters(cur realm, t *testing.T) {
	defer resetTestState()
	resetTestState()

	uassert.Equal(t, int64(100000), DrinkPrice(cross(cur), DrinkAle))
	uassert.Equal(t, int64(250000), DrinkPrice(cross(cur), DrinkMead))
	uassert.Equal(t, int64(400000), DrinkPrice(cross(cur), DrinkStout))
	uassert.Equal(t, int64(1000000), DrinkPrice(cross(cur), DrinkReserve))
	uassert.Equal(t, "Ale", DrinkName(cross(cur), DrinkAle))
	uassert.Equal(t, "Reserve", DrinkName(cross(cur), DrinkReserve))
	uassert.Equal(t, creator, Creator(cross(cur)))
}
