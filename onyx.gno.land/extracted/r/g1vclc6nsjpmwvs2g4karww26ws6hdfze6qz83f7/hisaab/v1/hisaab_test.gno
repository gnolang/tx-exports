package hisaab

import (
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

// The exported functions take the caller from the realm context, so a user
// cannot act for someone else by passing an address.
func TestCrossingCalls(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(ravi))
	id := Record(cross(cur), priya, "750", "Goa trip fuel")
	uassert.Equal(t, uint64(1), id)

	// ravi cannot confirm his own claim
	uassert.AbortsWithMessage(t, cur, ErrNotDebtor.Error(), func() { Confirm(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(priya))
	Confirm(cross(cur), id)
	Settle(cross(cur), id, "250")
	uassert.AbortsWithMessage(t, cur, ErrNotCreditor.Error(), func() { AcceptPayment(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(ravi))
	AcceptPayment(cross(cur), id)
	uassert.Equal(t, int64(50000), PairBalance(ravi, priya))
	Settle(cross(cur), id, "500")
	uassert.Equal(t, int64(0), PairBalance(ravi, priya))

	testing.SetRealm(testing.NewUserRealm(amit))
	uassert.AbortsWithMessage(t, cur, ErrSelf.Error(), func() { Record(cross(cur), amit, "1", "") })
	uassert.AbortsWithMessage(t, cur, errBadAmount.Error(), func() { Record(cross(cur), ravi, "lots", "") })
	id2 := Record(cross(cur), ravi, "40", "chai")
	testing.SetRealm(testing.NewUserRealm(ravi))
	Dispute(cross(cur), id2, "it was my treat")
	testing.SetRealm(testing.NewUserRealm(amit))
	Cancel(cross(cur), id2)
	testing.SetRealm(testing.NewUserRealm(ravi))
	uassert.AbortsWithMessage(t, cur, ErrClosed.Error(), func() { Settle(cross(cur), id2, "1") })
}

func TestRenderPages(t *testing.T) {
	reset()
	a, _ := record(ravi, priya, "1,200", "dinner at Fisherman's Wharf")
	confirm(priya, a)
	settle(ravi, a, "200")
	b, _ := record(amit, ravi, "99.50", "chai")
	settle(ravi, b, "1") // not confirmed, ignored

	home := Render("")
	uassert.True(t, strings.Contains(home, "# Hisaab"))
	uassert.True(t, strings.Contains(home, "**2** entries, **2** open, **₹1,000** confirmed"))
	uassert.True(t, strings.Contains(home, "dinner at Fisherman's Wharf"))
	uassert.True(t, strings.Contains(home, "$help&func=Record"))

	page := Render("addr/" + ravi.String())
	uassert.True(t, strings.Contains(page, "| ₹1,000 | ₹0 | **₹1,000** |"), page)
	uassert.True(t, strings.Contains(page, "₹1,000 of ₹1,200"), page)
	uassert.True(t, strings.Contains(page, "# Khata of g1"), page)
	uassert.True(t, strings.Contains(page, "owes you ₹1,000"))
	uassert.True(t, strings.Contains(page, "Waiting on you"))
	uassert.True(t, strings.Contains(page, "func=Confirm&id=2"))

	pp := Render("addr/" + priya.String())
	uassert.True(t, strings.Contains(pp, "you owe ₹1,000"))
	uassert.False(t, strings.Contains(pp, "Waiting on you"))

	pair := Render("pair/" + priya.String() + "/" + ravi.String())
	uassert.True(t, strings.Contains(pair, "owes"))
	uassert.True(t, strings.Contains(pair, "₹1,000**"))
	even := Render("pair/" + priya.String() + "/" + amit.String())
	uassert.True(t, strings.Contains(even, "All square"))

	uassert.True(t, strings.Contains(Render("entry/2"), "- Left: ₹99.50"))
	ent := Render("entry/1")
	uassert.True(t, strings.Contains(ent, "# Entry #1"))
	uassert.True(t, strings.Contains(ent, "creditor marked ₹200 received"))
	uassert.True(t, strings.Contains(ent, "func=Settle&id=1"))

	uassert.True(t, strings.Contains(Render("entry/99"), "Not found"))
	uassert.True(t, strings.Contains(Render("entry/x"), "Not found"))
	uassert.True(t, strings.Contains(Render("nope"), "Not found"))
	uassert.True(t, strings.Contains(Render("addr/g1bad"), "Invalid address"))
}
