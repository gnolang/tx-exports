package kitty

import (
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

// Tests for Correct, Repeat, multi-payer expenses, percent splits, itemized
// receipts and surcharges. The kitty is ada (creator), bo, cy and di.

func openFour(cur realm) int {
	return NewKitty(cross(cur), "expenses", "ada", string(bo)+":bo,"+string(cy)+":cy,"+string(di)+":di")
}

func TestCorrect(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := openFour(cur)
	e1 := AddExpense(cross(cur), id, "30", "", "all", "dinner")
	testing.SetRealm(testing.NewUserRealm(bo))
	uassert.AbortsContains(t, cur, "only the member who logged", func() { Correct(cross(cur), id, e1, "40", "", "all", "") })
	testing.SetRealm(testing.NewUserRealm(ada))
	uassert.AbortsContains(t, cur, "not an expense", func() { Correct(cross(cur), id, 99, "40", "", "all", "") })
	// A bad replacement changes nothing.
	uassert.AbortsContains(t, cur, "invalid amount", func() { Correct(cross(cur), id, e1, "x", "", "all", "") })
	uassert.Equal(t, 0, getKitty(id).voidOf(e1))

	n := Correct(cross(cur), id, e1, "40", "", "ada,bo", "dinner, fixed")
	k := getKitty(id)
	uassert.Equal(t, e1+2, n)
	uassert.Equal(t, e1+1, k.voidOf(e1))
	uassert.True(t, k.balance(ada) == 20_000_000 && k.balance(bo) == -20_000_000 && k.balance(cy) == 0)
	uassert.Equal(t, "ok", Audit(id))
	uassert.AbortsContains(t, cur, "already voided", func() { Correct(cross(cur), id, e1, "1", "", "all", "") })

	ids := itoa(id)
	link := func(n int) string { return "[event #" + itoa(n) + "](/r/g14gtf8hpxvcle0nz7eeed43vv3ejzmu66lvqw0l/kitty:" + ids + "/e/" + itoa(n) + ")" }
	old := Render(ids + "/e/" + itoa(e1))
	uassert.True(t, strings.Contains(old, "- **Corrected** by "+link(n)), old)
	uassert.False(t, strings.Contains(old, "Log it again"))
	page := Render(ids + "/e/" + itoa(n))
	uassert.True(t, strings.Contains(page, "- **Corrects** "+link(e1)), page)
	uassert.True(t, strings.Contains(page, "Correct this"))
	uassert.True(t, strings.Contains(Render(ids+"/e/"+itoa(e1+1)), "- **Replaced** by "+link(n)))

	// Not after the void window.
	testing.SkipHeights(72*3600/5 + 1)
	testing.SetRealm(testing.NewUserRealm(ada))
	uassert.AbortsContains(t, cur, "older than 72 hours", func() { Correct(cross(cur), id, n, "1", "", "all", "") })
	uassert.False(t, strings.Contains(Render(ids+"/e/"+itoa(n)), "Correct this"))
}

func TestRepeat(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := openFour(cur)
	rent := AddExpense(cross(cur), id, "", "ada:600,bo:300", "ada:40%,bo:30%,cy:30%", "#rent march")
	testing.SetRealm(testing.NewUserRealm(cy))
	n := Repeat(cross(cur), id, rent, "")
	k := getKitty(id)
	e := k.event(n)
	uassert.Equal(t, cy, e.Author)
	uassert.Equal(t, "#rent march", e.Note)
	uassert.Equal(t, rent, e.Ref)
	uassert.Equal(t, int64(900_000_000), e.Amount)
	uassert.Equal(t, 2, len(e.PaidBy))
	// Twice the same rent: ada paid 1200, owes 720; bo paid 600, owes 540.
	uassert.Equal(t, int64(480_000_000), k.balance(ada))
	uassert.Equal(t, int64(60_000_000), k.balance(bo))
	uassert.Equal(t, int64(-540_000_000), k.balance(cy))
	uassert.Equal(t, "ok", Audit(id))
	// The copy has its own slices.
	e.SharedBy[0] = di
	uassert.Equal(t, ada, k.event(rent).SharedBy[0])
	e.SharedBy[0] = ada

	n2 := Repeat(cross(cur), id, rent, "#rent april")
	uassert.Equal(t, "#rent april", k.event(n2).Note)
	page := Render(itoa(id) + "/e/" + itoa(n2))
	uassert.True(t, strings.Contains(page, "- **Repeats** [event #"+itoa(rent)+"]"), page)
	uassert.True(t, strings.Contains(page, "Log it again"))

	Void(cross(cur), id, n2, "")
	uassert.AbortsContains(t, cur, "is voided", func() { Repeat(cross(cur), id, n2, "") })
	uassert.AbortsContains(t, cur, "not an expense", func() { Repeat(cross(cur), id, n2+1, "") })
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsContains(t, cur, "not a member", func() { Repeat(cross(cur), id, rent, "") })
	uassert.Equal(t, "ok", Audit(id))
}

func TestMultiPayer(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := openFour(cur)
	n := AddExpense(cross(cur), id, "", "ada:50,bo:30", "all", "#food hotel")
	k := getKitty(id)
	e := k.event(n)
	uassert.Equal(t, int64(80_000_000), e.Amount)
	uassert.Equal(t, ada, e.Payer)
	uassert.Equal(t, int64(30_000_000), k.balance(ada))
	uassert.Equal(t, int64(10_000_000), k.balance(bo))
	uassert.Equal(t, int64(-20_000_000), k.balance(cy))
	uassert.Equal(t, "ok", Audit(id))

	// The payer field of AddExpense takes the same list; a given amount must match.
	uassert.AbortsContains(t, cur, "payers add up to 3 GNOT, but the expense is 4", func() {
		AddExpense(cross(cur), id, "4", "cy:1,di:2", "all", "")
	})
	AddExpense(cross(cur), id, "3", "cy:1,di:2", "all", "")
	uassert.AbortsContains(t, cur, "give every payer an amount", func() { AddExpense(cross(cur), id, "", "ada:1,bo", "all", "") })
	uassert.AbortsContains(t, cur, "appears twice", func() { AddExpense(cross(cur), id, "", "ada:1,ada:2", "all", "") })
	// One payer in the list is a plain expense.
	one := AddExpense(cross(cur), id, "", "bo:4", "all", "")
	uassert.Equal(t, 0, len(k.event(one).PaidBy))
	uassert.Equal(t, bo, k.event(one).Payer)
	uassert.Equal(t, "ok", Audit(id))

	// Stats, describe, event page and CSV show both payers.
	st := k.stats()
	uassert.Equal(t, int64(50_000_000), st.Paid[ada])
	uassert.Equal(t, int64(34_000_000), st.Paid[bo])
	uassert.Equal(t, int64(2_000_000), st.Paid[di])
	page := Render(itoa(id) + "/e/" + itoa(n))
	uassert.True(t, strings.Contains(page, "ada & bo paid 80 GNOT for everyone"), page)
	uassert.True(t, strings.Contains(page, "- **Paid by:** ada:50, bo:30 GNOT"), page)
	uassert.True(t, strings.Contains(page, "payer="+"ada%3A50%2Cbo%3A30"), page)
	home := Render(itoa(id))
	uassert.True(t, strings.Contains(home, "func=AddExpense&id="+itoa(id)+"&amount=&payer=ada%3A50%2Cbo%3A30"), home)
	uassert.True(t, strings.Contains(home, "func=AddItems&id="+itoa(id)))
	csv := Render(itoa(id) + "/csv")
	uassert.True(t, strings.Contains(csv, ",ada:50000000 bo:30000000,,80000000,"), csv)
	// A sharer who also paid can void; Audit still holds after.
	testing.SetRealm(testing.NewUserRealm(bo))
	Void(cross(cur), id, n, "")
	uassert.Equal(t, "ok", Audit(id))
	uassert.Equal(t, int64(0), k.balance(ada)+k.balance(bo)+k.balance(cy)+k.balance(di))

	// Audit catches a multi-payer expense whose payers do not add up.
	testing.SetRealm(testing.NewUserRealm(ada))
	m := AddExpense(cross(cur), id, "", "ada:5,bo:5", "all", "")
	k.event(m).PaidAmt[0]++
	uassert.True(t, strings.Contains(Audit(id), "expense #"+itoa(m)), Audit(id))
	k.event(m).PaidAmt[0]--
	uassert.Equal(t, "ok", Audit(id))
}

func TestPercentSplit(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := openFour(cur)
	k := getKitty(id)
	n := AddExpense(cross(cur), id, "10", "", "bo:40%, ada:60%", "")
	e := k.event(n)
	// Kitty order (ada first), whatever the typing order.
	uassert.Equal(t, ada, e.SharedBy[0])
	uassert.Equal(t, int64(6_000_000), e.ShareAmt[0])
	uassert.Equal(t, int64(4_000_000), e.ShareAmt[1])
	// Exact to the ugnot: 1 ugnot at 33.3/33.3/33.4%.
	n = AddExpense(cross(cur), id, "1ugnot", "", "ada:33.3%,bo:33.3%,cy:33.4%", "")
	uassert.Equal(t, int64(1), k.event(n).ShareAmt[2])
	n = AddExpense(cross(cur), id, "100ugnot", "", "ada:33.3%,bo:33.3%,cy:33.4%", "")
	e = k.event(n)
	uassert.Equal(t, int64(100), e.ShareAmt[0]+e.ShareAmt[1]+e.ShareAmt[2])
	uassert.Equal(t, int64(34), e.ShareAmt[2])

	uassert.AbortsContains(t, cur, "add up to 90.0%, not 100%", func() { AddExpense(cross(cur), id, "10", "", "ada:40%,bo:50%", "") })
	uassert.AbortsContains(t, cur, "invalid percentage", func() { AddExpense(cross(cur), id, "10", "", "ada:40%,bo:6", "") })
	uassert.AbortsContains(t, cur, "invalid percentage", func() { AddExpense(cross(cur), id, "10", "", "ada:0%,bo:100%", "") })
	uassert.AbortsContains(t, cur, "invalid percentage", func() { AddExpense(cross(cur), id, "10", "", "ada:33.33%,bo:66.67%", "") })
	uassert.AbortsContains(t, cur, "mix of custom", func() { AddExpense(cross(cur), id, "10", "", "ada:40%,bo", "") })
	uassert.Equal(t, "ok", Audit(id))
}

func TestItems(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := openFour(cur)
	k := getKitty(id)
	n := AddItems(cross(cur), id, "", " pizza  12 ada, bo;wine 20 all; ;2 kids menus 7.5 cy*2,di; tip 5 all", "#food")
	e := k.event(n)
	uassert.Equal(t, int64(44_500_000), e.Amount)
	uassert.Equal(t, "pizza 12 ada, bo; wine 20 all; 2 kids menus 7.5 cy*2,di; tip 5 all", e.Items)
	// ada: 6+5+1.25, bo: 6+5+1.25, cy: 5+5+1.25, di: 5+2.5+1.25
	want := []int64{12_250_000, 12_250_000, 11_250_000, 8_750_000}
	for i, m := range k.Members {
		uassert.Equal(t, m.Addr, e.SharedBy[i])
		uassert.Equal(t, want[i], e.ShareAmt[i])
	}
	uassert.Equal(t, "ok", Audit(id))
	page := Render(itoa(id) + "/e/" + itoa(n))
	uassert.True(t, strings.Contains(page, "- **Items:**\n  - pizza 12 ada, bo\n  - wine 20 all\n"), page)
	uassert.True(t, strings.Contains(Render(itoa(id)+"/csv"), "#food [pizza 12 ada"))

	// Payers may be several; their sum must match the receipt.
	AddItems(cross(cur), id, "bo:2,cy:1", "beer 3 all", "")
	uassert.AbortsContains(t, cur, "payers add up to", func() { AddItems(cross(cur), id, "bo:2", "beer 3 all", "") })
	uassert.AbortsContains(t, cur, "cannot read item", func() { AddItems(cross(cur), id, "", "pizza all", "") })
	uassert.AbortsContains(t, cur, "cannot read item", func() { AddItems(cross(cur), id, "", "pizza 12", "") })
	uassert.AbortsContains(t, cur, "list at least one item", func() { AddItems(cross(cur), id, "", " ", "") })
	uassert.AbortsContains(t, cur, "neither a member", func() { AddItems(cross(cur), id, "", "pizza 12 zed", "") })
	uassert.AbortsContains(t, cur, "list 1 to", func() {
		AddItems(cross(cur), id, "", strings.Repeat("a 1 all;", MaxItems+1), "")
	})
	uassert.AbortsContains(t, cur, "longer than", func() {
		AddItems(cross(cur), id, "", "pizza 1 all;"+strings.Repeat("x", MaxItemLen), "")
	})
	// Repeat keeps the items.
	r := Repeat(cross(cur), id, n, "")
	uassert.Equal(t, e.Items, k.event(r).Items)
	uassert.Equal(t, "ok", Audit(id))
}

func TestSurcharge(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := openFour(cur)
	k := getKitty(id)
	n := AddExpense(cross(cur), id, "84+10%", "", "all", "dinner")
	e := k.event(n)
	uassert.Equal(t, int64(92_400_000), e.Amount)
	uassert.Equal(t, int64(84_000_000), e.Base)
	page := Render(itoa(id) + "/e/" + itoa(n))
	uassert.True(t, strings.Contains(page, "- **Amount:** 84 GNOT + 8.4 GNOT tip/tax = 92.4 GNOT"), page)

	n = AddExpense(cross(cur), id, "84 + 5", "", "ada:50%,bo:50%", "")
	uassert.Equal(t, int64(89_000_000), k.event(n).Amount)
	n = AddExpense(cross(cur), id, "10ugnot+12.5%", "", "all", "") // 11.25 rounds to 11
	uassert.Equal(t, int64(11), k.event(n).Amount)
	uassert.Equal(t, int64(0), k.event(AddExpense(cross(cur), id, "10", "", "all", "")).Base)

	uassert.AbortsContains(t, cur, "invalid surcharge", func() { AddExpense(cross(cur), id, "84+101%", "", "all", "") })
	uassert.AbortsContains(t, cur, "invalid surcharge", func() { AddExpense(cross(cur), id, "84+x%", "", "all", "") })
	uassert.AbortsContains(t, cur, "amount is empty", func() { AddExpense(cross(cur), id, "84+", "", "all", "") })
	uassert.AbortsContains(t, cur, "amount too large", func() { AddExpense(cross(cur), id, "1000000000+1", "", "all", "") })
	// Exact shares must match the total with the surcharge.
	uassert.AbortsContains(t, cur, "but the expense is 11", func() { AddExpense(cross(cur), id, "10+10%", "", "ada:10", "") })
	AddExpense(cross(cur), id, "10+10%", "", "ada:5,bo:6", "")
	uassert.Equal(t, "ok", Audit(id))
}

func TestRepeatSkipsLeftMembers(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := NewKitty(cross(cur), "repeat-left", "ada", string(bo)+":bo")
	e1 := AddExpense(cross(cur), id, "10", "me", "ada,bo", "")
	RecordPayment(cross(cur), id, "bo", "5", "")
	testing.SetRealm(testing.NewUserRealm(bo))
	Leave(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(ada))
	uassert.AbortsContains(t, cur, "left kitty", func() { Repeat(cross(cur), id, e1, "") })
	uassert.Equal(t, int64(0), getKitty(id).balance(bo))
	uassert.Equal(t, "ok", Audit(id))
}
