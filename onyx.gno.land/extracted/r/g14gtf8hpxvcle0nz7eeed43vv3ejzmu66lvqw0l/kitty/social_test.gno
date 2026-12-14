package kitty

import (
	"encoding/base64"
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

// Tests for comments, disputes, acks, nudges and tag emoji. The kitty is
// ada (creator), bo, cy and di (openFour).

func TestComment(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := openFour(cur)
	e1 := AddExpense(cross(cur), id, "30", "", "ada,bo,cy", "dinner")
	testing.SetRealm(testing.NewUserRealm(di))
	c := Comment(cross(cur), id, e1, "I was not there <b>")
	k := getKitty(id)
	uassert.Equal(t, e1+1, c)
	uassert.True(t, k.event(c).Kind == KindComment)
	uassert.Equal(t, e1, k.event(c).Target)
	uassert.Equal(t, 1, k.money) // not money
	uassert.AbortsContains(t, cur, "no event #99", func() { Comment(cross(cur), id, 99, "x") })
	uassert.AbortsContains(t, cur, "text is required", func() { Comment(cross(cur), id, e1, "  ") })
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsContains(t, cur, "not a member", func() { Comment(cross(cur), id, e1, "hi") })
	// A comment on a comment works too.
	testing.SetRealm(testing.NewUserRealm(ada))
	Comment(cross(cur), id, c, "ok")

	ids := itoa(id)
	page := Render(ids + "/e/" + itoa(e1))
	uassert.True(t, strings.Contains(page, "## Comments\n\n- **di** · "), page)
	uassert.True(t, strings.Contains(page, `I was not there \<b\>`), page)
	uassert.True(t, strings.Contains(page, attr(helpLink("Comment", "id", ids, "eventID", itoa(e1), "text", ""))), page)
	cp := Render(ids + "/e/" + itoa(c))
	uassert.True(t, strings.Contains(cp, "di commented on #"+itoa(e1)), cp)
	uassert.True(t, strings.Contains(cp, "- **On:** [event #"+itoa(e1)+"]"), cp)
	uassert.True(t, strings.Contains(cp, "- **ada** · "), "comments on a comment")
	csv := Render(ids + "/csv")
	uassert.True(t, strings.Contains(csv, ",comment,di,,,,,on #"+itoa(e1)+": I was not there <b>,"), csv)
	uassert.Equal(t, "ok", Audit(id))
}

func TestDispute(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := openFour(cur)
	e1 := AddExpense(cross(cur), id, "30", "", "ada,bo,cy", "#food dinner")
	ids := itoa(id)
	k := getKitty(id)
	testing.SetRealm(testing.NewUserRealm(di))
	uassert.AbortsContains(t, cur, "only members who share", func() { Dispute(cross(cur), id, e1, "no") })
	testing.SetRealm(testing.NewUserRealm(bo))
	uassert.AbortsContains(t, cur, "text is required", func() { Dispute(cross(cur), id, e1, "") })
	d := Dispute(cross(cur), id, e1, "I had soup only")
	uassert.AbortsContains(t, cur, "already disputed", func() { Dispute(cross(cur), id, e1, "again") })
	uassert.AbortsContains(t, cur, "not an expense", func() { Dispute(cross(cur), id, d, "x") })
	testing.SetRealm(testing.NewUserRealm(cy))
	Dispute(cross(cur), id, e1, "me too")
	uassert.Equal(t, 2, len(k.disputes(e1)))

	page := Render(ids)
	uassert.True(t, strings.Contains(page, "> [!WARNING] Disputed expenses\n> - [#"+itoa(e1)+"]"), page)
	uassert.True(t, strings.Contains(page, "bo disputes it (I had soup only)"), page)
	uassert.True(t, strings.Contains(page, "⚠️ **disputed** · seen by 1/3"), page)
	uassert.True(t, strings.Contains(Render(ids+"/history"), "⚠️ **disputed**"))
	ev := Render(ids + "/e/" + itoa(e1))
	uassert.True(t, strings.Contains(ev, "> [!WARNING] Disputed by bo\n> I had soup only"), ev)
	uassert.True(t, strings.Contains(ev, "Withdraw my dispute"), ev)

	// Withdraw: only your own, once.
	testing.SetRealm(testing.NewUserRealm(ada))
	uassert.AbortsContains(t, cur, "no open dispute", func() { Resolve(cross(cur), id, e1) })
	testing.SetRealm(testing.NewUserRealm(bo))
	Resolve(cross(cur), id, e1)
	uassert.AbortsContains(t, cur, "no open dispute", func() { Resolve(cross(cur), id, e1) })
	uassert.Equal(t, 1, len(k.disputes(e1)))
	uassert.True(t, strings.Contains(Render(ids), "cy disputes it (me too)"))
	uassert.False(t, strings.Contains(Render(ids), "bo disputes it"))
	uassert.True(t, k.event(k.count).Kind == KindResolve && k.event(k.count).Ref == d)

	// The author's correction clears the rest.
	testing.SetRealm(testing.NewUserRealm(ada))
	n := Correct(cross(cur), id, e1, "20", "", "ada,bo", "#food dinner")
	uassert.Equal(t, 0, k.disputed.Size())
	page = Render(ids)
	uassert.False(t, strings.Contains(page, "Disputed expenses"), page)
	uassert.False(t, strings.Contains(page, "**disputed**"))
	testing.SetRealm(testing.NewUserRealm(cy))
	uassert.AbortsContains(t, cur, "is voided", func() { Dispute(cross(cur), id, e1, "x") })
	uassert.AbortsContains(t, cur, "only members who share", func() { Dispute(cross(cur), id, n, "x") })
	uassert.Equal(t, "ok", Audit(id))
}

func TestAck(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := openFour(cur)
	e1 := AddExpense(cross(cur), id, "40", "", "all", "")
	ids := itoa(id)
	uassert.AbortsContains(t, cur, "already saw", func() { Ack(cross(cur), id, e1) }) // logging counts
	testing.SetRealm(testing.NewUserRealm(bo))
	Ack(cross(cur), id, e1)
	uassert.AbortsContains(t, cur, "already saw", func() { Ack(cross(cur), id, e1) })
	testing.SetRealm(testing.NewUserRealm(cy))
	Ack(cross(cur), id, e1)
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsContains(t, cur, "not a member", func() { Ack(cross(cur), id, e1) })

	h := Render(ids + "/history")
	uassert.True(t, strings.Contains(h, "for everyone · seen by 3/4 |"), h)
	uassert.True(t, strings.Contains(h, "bo saw #"+itoa(e1)), h)
	ev := Render(ids + "/e/" + itoa(e1))
	uassert.True(t, strings.Contains(ev, "**Seen by 3/4:** ada, bo, cy"), ev)
	uassert.True(t, strings.Contains(ev, attr(helpLink("Ack", "id", ids, "eventID", itoa(e1)))), ev)

	// Only sharers ack.
	testing.SetRealm(testing.NewUserRealm(ada))
	e2 := AddExpense(cross(cur), id, "4", "", "ada,bo", "")
	testing.SetRealm(testing.NewUserRealm(di))
	uassert.AbortsContains(t, cur, "only members who share", func() { Ack(cross(cur), id, e2) })
	uassert.Equal(t, 2, getKitty(id).money)
	uassert.Equal(t, "ok", Audit(id))
}

func TestNudge(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := openFour(cur)
	AddExpense(cross(cur), id, "20", "", "ada,cy", "")
	ids := itoa(id)
	testing.SetRealm(testing.NewUserRealm(bo))
	uassert.AbortsContains(t, cur, "cy does not owe you", func() { Nudge(cross(cur), id, "cy") })
	testing.SetRealm(testing.NewUserRealm(cy))
	uassert.AbortsContains(t, cur, "ada does not owe you", func() { Nudge(cross(cur), id, "ada") })
	testing.SetRealm(testing.NewUserRealm(ada))
	n := Nudge(cross(cur), id, "cy")
	e := getKitty(id).event(n)
	uassert.True(t, e.Kind == KindNudge && e.Payer == cy && e.To == ada)
	uassert.AbortsContains(t, cur, "already nudged cy", func() { Nudge(cross(cur), id, "cy") })

	page := Render(ids)
	uassert.True(t, strings.Contains(page, "*ada nudged cy just now*"), page)
	uassert.True(t, strings.Contains(page, `label="ada: nudge cy"`), page)
	uassert.True(t, strings.Contains(Render(ids+"/history"), "ada nudged cy to pay"))

	testing.SkipHeights(2 * 3600 / 5)
	uassert.True(t, strings.Contains(Render(ids), "*ada nudged cy 2h ago*"))
	testing.SkipHeights(22*3600/5 + 1)
	testing.SetRealm(testing.NewUserRealm(ada))
	Nudge(cross(cur), id, "cy")
	uassert.True(t, strings.Contains(Render(ids), "*ada nudged cy just now*"))
	uassert.Equal(t, "ok", Audit(id))
}

func TestSocialCap(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := openFour(cur)
	e1 := AddExpense(cross(cur), id, "4", "", "all", "")
	k := getKitty(id)
	k.count = MaxEvents - reservedEvents // social events stop at the soft cap
	uassert.AbortsContains(t, cur, "almost full", func() { Comment(cross(cur), id, e1, "x") })
	k.count = 1

	// Chatter has its own share of the log: a member who spams comments
	// hits MaxSocial long before expenses or settling are affected.
	k.chats = MaxSocial
	uassert.AbortsContains(t, cur, "comments, acks and nudges", func() { Comment(cross(cur), id, e1, "x") })
	AddExpense(cross(cur), id, "2", "", "all", "") // expenses still go in
	k.chats = 0
	k.settings = MaxSettings
	uassert.AbortsContains(t, cur, "settings changes", func() { SetHidden(cross(cur), id, true) })
	k.settings = 0
}

func TestMinimumPayment(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := openFour(cur)
	AddExpense(cross(cur), id, "4", "", "all", "") // bo, cy, di owe ada 1 GNOT each
	// A dust payment that does not clear the debt is refused...
	uassert.AbortsContains(t, cur, "at least 0.01 GNOT", func() { RecordPayment(cross(cur), id, "bo", "0.001", "") })
	uassert.AbortsContains(t, cur, "at least 0.01 GNOT", func() { Forgive(cross(cur), id, "bo", "0.001", "") })
	// ...but 0.01 GNOT or more is fine, and so is the exact rest.
	RecordPayment(cross(cur), id, "bo", "0.01", "")
	RecordPayment(cross(cur), id, "bo", "0.99", "")
	uassert.Equal(t, int64(0), getKitty(id).balance(bo))
	uassert.Equal(t, "ok", Audit(id))
}

func TestVoidWindowFloor(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := openFour(cur)
	uassert.AbortsContains(t, cur, "24 to 720 hours", func() { SetVoidWindow(cross(cur), id, 1) })
	SetVoidWindow(cross(cur), id, 24)
	uassert.Equal(t, 24, getKitty(id).voidHours())
}

func TestTagEmoji(cur realm, t *testing.T) {
	uassert.Equal(t, "🛒 #groceries", tagLabel("groceries"))
	uassert.Equal(t, "#taxi", tagLabel("taxi"))
	testing.SetRealm(testing.NewUserRealm(ada))
	id := openFour(cur)
	AddExpense(cross(cur), id, "6", "", "all", "#drinks beers")
	AddExpense(cross(cur), id, "4", "", "all", "#transport bus")
	page := Render(itoa(id))
	uassert.True(t, strings.Contains(page, "[🍻 #drinks]("+realmLink(itoa(id)+"/tag/drinks")+") | 6 | 60% | 1 |"), page)
	uassert.True(t, strings.Contains(page, "| 🍻 \\#drinks beers |"), "history notes get the emoji")
	i := strings.Index(page, "![Spending by tag](data:image/svg+xml;base64,")
	uassert.True(t, i >= 0)
	rest := page[i+len("![Spending by tag](data:image/svg+xml;base64,"):]
	svg, err := base64.StdEncoding.DecodeString(rest[:strings.IndexByte(rest, ')')])
	uassert.NoError(t, err)
	uassert.True(t, strings.Contains(string(svg), ">🚕 #transport<"), string(svg))
}
