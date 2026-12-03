package tab

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/ufmt/v0"
)

var (
	ana  = testutils.TestAddress("ana")
	ben  = testutils.TestAddress("ben")
	cleo = testutils.TestAddress("cleo")
	dov  = testutils.TestAddress("dov")

	realmAddr = chain.PackageAddress("gno.land/r/g1kc0qceav30jht5d3ue7nmadxehlw7jvvrtprf0/tab/v2")
)

// friday opens a GNOT tab for ana, ben and cleo with two rounds on it.
//
//	ana paid 30 for everyone  -> ana +20, ben -10, cleo -10
//	ben paid 12 for ana, cleo -> ana +14, ben +2, cleo -16
func friday(cur realm, t *testing.T) int {
	testing.SetRealm(testing.NewUserRealm(ana))
	id := OpenTab(cross(cur), "Friday", "", ben.String()+", "+cleo.String(), "ana")
	testing.SetRealm(testing.NewUserRealm(ben))
	SetNickname(cross(cur), id, "ben")
	testing.SetRealm(testing.NewUserRealm(cleo))
	SetNickname(cross(cur), id, "cleo")

	testing.SetRealm(testing.NewUserRealm(ana))
	AddExpense(cross(cur), id, "First round", "30", "")
	testing.SetRealm(testing.NewUserRealm(ben))
	AddExpense(cross(cur), id, "Chips", "12", "ana, cleo")
	return id
}

func TestBalancesAndPlan(cur realm, t *testing.T) {
	id := friday(cur, t)
	uassert.Equal(t, int64(14_000_000), Balance(id, ana))
	uassert.Equal(t, int64(2_000_000), Balance(id, ben))
	uassert.Equal(t, int64(-16_000_000), Balance(id, cleo))

	plan := getTab(id).plan()
	uassert.Equal(t, 2, len(plan))
	uassert.Equal(t, cleo.String(), plan[0].From)
	uassert.Equal(t, ana.String(), plan[0].To)
	uassert.Equal(t, int64(14_000_000), plan[0].Amount)
}

func TestWeightedSplitIsExact(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ana))
	id := OpenTab(cross(cur), "Rent", "USD", ben.String()+" "+cleo.String(), "ana")
	AddExpense(cross(cur), id, "Deposit", "100", "ana:2, "+ben.String()+", "+cleo.String())
	// 100.00 at 2:1:1 = 50, 25, 25; ana paid it all, so she's owed 50.
	uassert.Equal(t, int64(5000), Balance(id, ana))
	uassert.Equal(t, int64(-2500), Balance(id, ben))

	AddExpense(cross(cur), id, "Cleaning", "10", "")
	// 10.00 three ways: 3.34 / 3.33 / 3.33, nothing lost.
	var sum int64
	for _, m := range []address{ana, ben, cleo} {
		sum += Balance(id, m)
	}
	uassert.Equal(t, int64(0), sum)
}

func TestPayInGNOT(cur realm, t *testing.T) {
	id := friday(cur, t)
	bank := banker.NewReadonlyBanker()
	before := bank.GetCoin(ana, "ugnot")

	// The -send coins land on the realm before the call runs.
	sent := chain.Coins{{"ugnot", 14_000_000}}
	testing.IssueCoins(realmAddr, sent)
	testing.SetOriginSend(sent)
	testing.SetRealm(testing.NewUserRealm(cleo))
	Pay(cross(cur), id, ana)
	testing.SetOriginSend(nil)

	uassert.Equal(t, before+14_000_000, bank.GetCoin(ana, "ugnot"))
	uassert.Equal(t, int64(0), bank.GetCoin(realmAddr, "ugnot"))
	uassert.Equal(t, int64(0), Balance(id, ana))
	uassert.Equal(t, int64(-2_000_000), Balance(id, cleo))

	// On-chain payments are final.
	testing.SetRealm(testing.NewUserRealm(ana))
	uassert.AbortsWithMessage(t, cur, "GNOT payments can't be voided; the coins already moved", func() {
		Void(cross(cur), id, 3)
	})
}

func TestPayGuards(cur realm, t *testing.T) {
	id := friday(cur, t)
	// testing.SetRealm only takes effect in the frame that calls it, so the
	// caller is set here and the closures just make the call.
	send := func(amount int64) {
		sent := chain.Coins{{"ugnot", amount}}
		testing.IssueCoins(realmAddr, sent)
		testing.SetOriginSend(sent)
	}

	send(15_000_000)
	testing.SetRealm(testing.NewUserRealm(cleo))
	uassert.AbortsWithMessage(t, cur, "that's more than is owed; at most 14 GNOT", func() { Pay(cross(cur), id, ana) })

	send(1)
	testing.SetRealm(testing.NewUserRealm(ben))
	uassert.AbortsWithMessage(t, cur, "the payer doesn't owe anything on this tab", func() { Pay(cross(cur), id, ana) })

	testing.SetRealm(testing.NewUserRealm(cleo))
	uassert.AbortsWithMessage(t, cur, "can't pay yourself", func() { Pay(cross(cur), id, cleo) })
	send(3_000_000)
	uassert.AbortsWithMessage(t, cur, "that's more than is owed; at most 2 GNOT", func() { Pay(cross(cur), id, ben) })

	testing.SetRealm(testing.NewUserRealm(dov))
	uassert.AbortsWithMessage(t, cur, "you're not on this tab", func() { Pay(cross(cur), id, ana) })

	// A script or another realm in the middle could have pocketed the coins
	// before calling us, so only direct wallet calls may pay.
	send(1_000_000)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/middleman"))
	uassert.AbortsWithMessage(t, cur, "call Pay directly from your wallet (maketx call), not through a script or realm", func() {
		Pay(cross(cur), id, ana)
	})
	testing.SetOriginSend(nil)
}

func TestOffChainSettlement(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ana))
	id := OpenTab(cross(cur), "Trip", "eur", ben.String(), "ana")
	AddExpense(cross(cur), id, "Hotel", "240", "")
	uassert.Equal(t, int64(-12000), Balance(id, ben))

	// Ben can't declare his own debt paid: as far as the realm is concerned
	// he'd be confirming that ana paid *him*, and she owes nothing.
	testing.SetRealm(testing.NewUserRealm(ben))
	uassert.AbortsWithMessage(t, cur, "the payer doesn't owe anything on this tab", func() {
		GotPaid(cross(cur), id, "ana", "120", "")
	})
	// ...and can't use Pay on a EUR tab.
	sent := chain.Coins{{"ugnot", 1}}
	testing.IssueCoins(realmAddr, sent)
	testing.SetOriginSend(sent)
	uassert.AbortsWithMessage(t, cur, "this tab is in EUR; settle it off chain and have the recipient call GotPaid", func() {
		Pay(cross(cur), id, ana)
	})
	testing.SetOriginSend(nil)

	// Ana confirms she got 100 in cash.
	testing.SetRealm(testing.NewUserRealm(ana))
	n := GotPaid(cross(cur), id, ben.String(), "100", "cash at the airport")
	uassert.Equal(t, int64(-2000), Balance(id, ben))

	// She can take it back if it was a mistake; ben can't.
	testing.SetRealm(testing.NewUserRealm(ben))
	uassert.AbortsWithMessage(t, cur, "only the person who confirmed a payment can void it", func() { Void(cross(cur), id, n) })
	testing.SetRealm(testing.NewUserRealm(ana))
	Void(cross(cur), id, n)
	uassert.Equal(t, int64(-12000), Balance(id, ben))
}

func TestVoidExpense(cur realm, t *testing.T) {
	id := friday(cur, t)
	testing.SetRealm(testing.NewUserRealm(ana))
	uassert.AbortsWithMessage(t, cur, "only the person who logged an expense can void it", func() { Void(cross(cur), id, 2) })
	testing.SetRealm(testing.NewUserRealm(ben))
	Void(cross(cur), id, 2)
	uassert.Equal(t, int64(20_000_000), Balance(id, ana))
	uassert.AbortsWithMessage(t, cur, "already voided", func() { Void(cross(cur), id, 2) })
}

func TestInputValidation(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ana))
	uassert.AbortsWithMessage(t, cur, "tab name can't be empty", func() { OpenTab(cross(cur), "  ", "", "", "") })
	uassert.AbortsWithMessage(t, cur, "currency must be GNOT or a 3-letter code like USD", func() { OpenTab(cross(cur), "x", "dollars", "", "") })
	uassert.AbortsWithMessage(t, cur, "invalid address: nope", func() { OpenTab(cross(cur), "x", "", "nope", "") })

	id := OpenTab(cross(cur), "x", "USD", ben.String(), "ana")
	uassert.AbortsWithMessage(t, cur, "amount should look like 12.50 (max 2 decimals)", func() { AddExpense(cross(cur), id, "a", "1.234", "") })
	uassert.AbortsWithMessage(t, cur, "not on this tab: zed", func() { AddExpense(cross(cur), id, "a", "1", "zed") })
	uassert.AbortsWithMessage(t, cur, "ana is listed twice", func() { AddExpense(cross(cur), id, "a", "1", "ana, ana") })
	uassert.AbortsWithMessage(t, cur, "nicknames are 2-16 characters: a-z, 0-9, - and _", func() { SetNickname(cross(cur), id, "<b>") })
	uassert.AbortsWithMessage(t, cur, "nicknames are 2-16 characters: a-z, 0-9, - and _", func() { SetNickname(cross(cur), id, "g1fake") })

	testing.SetRealm(testing.NewUserRealm(dov))
	uassert.AbortsWithMessage(t, cur, "you're not on this tab", func() { AddExpense(cross(cur), id, "a", "1", "") })
}

func TestDashboard(cur realm, t *testing.T) {
	// Tests share realm state, so this one uses people no other test touches.
	kim := testutils.TestAddress("kim")
	lou := testutils.TestAddress("lou")
	mo := testutils.TestAddress("mo")

	testing.SetRealm(testing.NewUserRealm(lou))
	gnotTab := OpenTab(cross(cur), "Pizza", "", kim.String(), "lou")
	AddExpense(cross(cur), gnotTab, "Two large", "28", "") // kim owes lou 14 GNOT

	testing.SetRealm(testing.NewUserRealm(kim))
	SetNickname(cross(cur), gnotTab, "kim")
	eurTab := OpenTab(cross(cur), "Flat", "EUR", lou.String(), "kim")
	AddExpense(cross(cur), eurTab, "Internet", "30", "") // lou owes kim 15 EUR

	out := Render("u/" + kim.String())
	uassert.True(t, strings.Contains(out, "| GNOT | **14** | — |"), out)
	uassert.True(t, strings.Contains(out, "| EUR | — | **15.00** |"), out)
	// GNOT debts get a pay link, EUR credits get a confirm link.
	uassert.True(t, strings.Contains(out, "- Pay **lou** 14 GNOT on [Pizza]"), out)
	uassert.True(t, strings.Contains(out, ufmt.Sprintf("func=Pay&tabID=%d&to=%s&.send=14000000ugnot", gnotTab, lou.String())), out)
	uassert.True(t, strings.Contains(out, "owes you 15.00 EUR on [Flat]"), out)
	uassert.True(t, strings.Contains(out, "func=GotPaid&tabID="+strconv.Itoa(eurTab)), out)
	uassert.True(t, strings.Contains(out, "## Recent activity"), out)
	uassert.True(t, strings.Contains(out, "**kim** paid 30.00 EUR for *Internet*"), out)

	// Someone with nothing outstanding gets a clean slate.
	testing.SetRealm(testing.NewUserRealm(mo))
	id := OpenTab(cross(cur), "Solo", "", "", "mo")
	AddExpense(cross(cur), id, "Coffee", "2", "")
	uassert.True(t, strings.Contains(Render("u/"+mo.String()), "Nothing to do. You're square on every tab."), "square")
}

func TestRender(cur realm, t *testing.T) {
	id := friday(cur, t)
	testing.SetRealm(testing.NewUserRealm(ana))
	AddExpense(cross(cur), id, "[click me](https://evil.example) | **x**", "3", "")

	out := Render("")
	uassert.True(t, strings.Contains(out, "<gno-form exec=\"OpenTab\">"), "home has the open form")
	uassert.True(t, strings.Contains(out, "[Friday]"), "home lists the tab")

	out = Render(strconv.Itoa(id))
	uassert.True(t, strings.Contains(out, "## Settle up"), out)
	uassert.True(t, strings.Contains(out, "**cleo** pays **ana**"), out)
	uassert.True(t, strings.Contains(out, "data:image/svg+xml;base64,"), "has the diagram")
	uassert.True(t, strings.Contains(out, "$help&func=Pay&tabID="), "has pay links")
	uassert.False(t, strings.Contains(out, "[click me](https://evil.example)"), "memo must be escaped")

	uassert.True(t, strings.Contains(Render("u/"+ana.String()), "[Friday]"), "user page lists the tab")
	uassert.True(t, strings.Contains(Render("find?addr="+ana.String()), "[Friday]"), "lookup form works")
	uassert.True(t, strings.Contains(Render(""), "## Latest activity"), "home has the feed")
	uassert.True(t, strings.Contains(Render(""), "**ben** paid 12 GNOT for *Chips*"), Render(""))
	uassert.False(t, strings.Contains(Render(""), "[click me](https://evil.example)"), "feed memo must be escaped")
	uassert.True(t, strings.Contains(Render("999"), "# Not found"), "unknown tab")
	uassert.True(t, strings.Contains(Render("u/<script>"), "doesn't look like"), "bad address")
}
