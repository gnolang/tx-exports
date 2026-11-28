package tabtally

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
)

func reset() {
	tabs = *new(avl.Tree)
	byMember = *new(avl.Tree)
	lastID = 0
	totalSettled = 0
}

func members() string { return string(bob) + "," + string(carol) }

func TestCreateTab(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := CreateTab(cross(cur), "Friday dinner", members())
	uassert.Equal(t, 1, id)
	tab := mustTab(1)
	uassert.Equal(t, 3, len(tab.Ledger.Members()))
	uassert.Equal(t, alice, tab.Owner)
	uassert.Equal(t, 1, len(memberTabs(bob)))

	uassert.AbortsWithMessage(t, cur, "tab needs a name", func() { CreateTab(cross(cur), "  ", members()) })
	uassert.AbortsWithMessage(t, cur, "invalid address: nope", func() { CreateTab(cross(cur), "x", "nope") })
	// alone is not a tab
	uassert.AbortsWithMessage(t, cur, "a tab needs at least 2 members", func() { CreateTab(cross(cur), "x", "") })
}

func TestExpensesAndRender(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	CreateTab(cross(cur), "Trip", members())

	testing.SetRealm(testing.NewUserRealm(alice))
	eid := AddExpense(cross(cur), 1, "Hotel *bold* [x](http://evil)", 90000000, "", "")
	uassert.Equal(t, 1, eid)
	testing.SetRealm(testing.NewUserRealm(bob))
	AddExpense(cross(cur), 1, "Taxi", 30000000, string(bob)+","+string(carol), "")

	tab := mustTab(1)
	uassert.Equal(t, int64(60000000), tab.Ledger.Net(alice))
	uassert.Equal(t, int64(-15000000), tab.Ledger.Net(bob))
	uassert.Equal(t, int64(-45000000), tab.Ledger.Net(carol))

	out := Render("tab/1")
	uassert.True(t, strings.Contains(out, "45 GNOT"), "plan shows carol paying 45 GNOT")
	uassert.True(t, strings.Contains(out, "Settle up"))
	// user text must not be able to inject markdown links or emphasis
	uassert.False(t, strings.Contains(out, "http://evil"), "link text neutralised")
	uassert.False(t, strings.Contains(out, "](http"), "no injected link")

	// strangers cannot log expenses
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("mallory")))
	uassert.AbortsWithMessage(t, cur, "only members can add expenses", func() { AddExpense(cross(cur), 1, "x", 5, "", "") })

	// only the payer can void, and the books return to the previous state
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "only the payer can void an expense", func() { VoidExpense(cross(cur), 1, 1) })
	VoidExpense(cross(cur), 1, 2)
	uassert.Equal(t, int64(-30000000), tab.Ledger.Net(bob))
	uassert.AbortsWithMessage(t, cur, "already voided", func() { VoidExpense(cross(cur), 1, 2) })
	urequire.NoError(t, tab.Ledger.Check())
}

func TestWeights(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	CreateTab(cross(cur), "Weights", string(bob))
	AddExpense(cross(cur), 1, "Wine", 100, "", "1,3")
	uassert.Equal(t, int64(-75), mustTab(1).Ledger.Net(bob))
	uassert.AbortsWithMessage(t, cur, "invalid weight: x", func() { AddExpense(cross(cur), 1, "bad", 10, "", "1,x") })
	uassert.AbortsWithMessage(t, cur, "weights must be positive and match the participants", func() { AddExpense(cross(cur), 1, "bad", 10, "", "1") })
}

func TestSettleForwardsCoins(cur realm, t *testing.T) {
	reset()
	realmAddr := chain.PackageAddress("gno.land/r/g1xvwzrawyfk2t6d460efrtark9nzzqnshv6zdfe/tabtally")
	testing.SetRealm(testing.NewUserRealm(alice))
	CreateTab(cross(cur), "Settle", members())
	AddExpense(cross(cur), 1, "Dinner", 90000000, "", "") // bob and carol owe alice 30 GNOT each

	// Coins arrive at the realm with the call, as on chain.
	pay := chain.Coins{{Denom: "ugnot", Amount: 30000000}}
	testing.IssueCoins(realmAddr, pay)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(pay)
	Settle(cross(cur), 1, alice)

	tab := mustTab(1)
	uassert.Equal(t, int64(0), tab.Ledger.Net(bob))
	uassert.Equal(t, int64(30000000), tab.Ledger.Net(alice))
	uassert.Equal(t, 1, len(tab.Payments))
	uassert.Equal(t, int64(30000000), totalSettled)
	uassert.Equal(t, int64(30000000), bal(alice))
	uassert.Equal(t, int64(0), bal(realmAddr))

	// can't void history once money has moved
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "cannot void expenses after settlement has started", func() { VoidExpense(cross(cur), 1, 1) })

	// Bob owes nothing now, so a second payment is rejected
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.IssueCoins(realmAddr, pay)
	testing.SetOriginSend(pay)
	uassert.AbortsWithMessage(t, cur, "payer does not owe anything", func() { Settle(cross(cur), 1, alice) })

	// Carol cannot overpay or pay someone who is not owed
	testing.SetRealm(testing.NewUserRealm(carol))
	over := chain.Coins{{Denom: "ugnot", Amount: 30000001}}
	testing.SetOriginSend(over)
	uassert.AbortsWithMessage(t, cur, "payment is larger than the debt or the credit", func() { Settle(cross(cur), 1, alice) })
	testing.SetOriginSend(pay)
	uassert.AbortsWithMessage(t, cur, "recipient is not owed anything", func() { Settle(cross(cur), 1, bob) })

	// wrong denom / nothing sent
	testing.SetOriginSend(chain.Coins{{Denom: "uatom", Amount: 5}})
	uassert.AbortsWithMessage(t, cur, "send exactly one ugnot amount with this call", func() { Settle(cross(cur), 1, alice) })
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "send exactly one ugnot amount with this call", func() { Settle(cross(cur), 1, alice) })

	// Carol pays up and the tab is settled
	testing.SetOriginSend(pay)
	Settle(cross(cur), 1, alice)
	uassert.True(t, tab.Ledger.IsSettled())
	uassert.True(t, strings.Contains(Render("tab/1"), "All settled"))
	uassert.True(t, strings.Contains(Render(""), "settled"))
}

func TestRenderRoutes(cur realm, t *testing.T) {
	reset()
	uassert.True(t, strings.Contains(Render(""), "No tabs yet"))
	uassert.True(t, strings.Contains(Render("tab/9"), "no tab 9"))
	uassert.True(t, strings.Contains(Render("tab/x"), "Not found"))
	uassert.True(t, strings.Contains(Render("nope"), "Not found"))
	testing.SetRealm(testing.NewUserRealm(alice))
	CreateTab(cross(cur), "A", string(bob))
	uassert.True(t, strings.Contains(Render("member/"+string(bob)), "A"))
	uassert.True(t, strings.Contains(Render("member/zzz"), "valid address"))
}

func TestFormatting(t *testing.T) {
	uassert.Equal(t, "0 GNOT", gnot(0))
	uassert.Equal(t, "1.5 GNOT", gnot(1500000))
	uassert.Equal(t, "0.000001 GNOT", gnot(1))
	uassert.Equal(t, "-2 GNOT", gnot(-2000000))
	uassert.Equal(t, "+2 GNOT", signed(2000000))
	uassert.Equal(t, "a b", clean("a\nb", 10))
	uassert.Equal(t, "a", clean("a[b]", 2))
	uassert.Equal(t, "see http evil.com", clean("see http://evil.com", 40))
}

func bal(a address) int64 { return banker.NewReadonlyBanker().GetCoin(a, "ugnot") }
