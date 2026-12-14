package kitty

import (
	"chain"
	"encoding/base64"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/uassert/v0"
)

// Tests for the settings: rename, description, budget, due date, unit,
// creator, admins and open join. The kitty is ada (creator), bo, cy and di.

func TestRenameDescription(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := openFour(cur)
	ids := itoa(id)
	Rename(cross(cur), id, "  Lisbon trip ")
	k := getKitty(id)
	uassert.Equal(t, "Lisbon trip", k.Name)
	e := k.event(k.count)
	uassert.True(t, e.Kind == KindSetting)
	uassert.Equal(t, "name", e.Field)
	uassert.Equal(t, 0, k.money)
	uassert.AbortsContains(t, cur, "name is required", func() { Rename(cross(cur), id, " ") })
	SetDescription(cross(cur), id, "Flat <b>*rent*</b> & bills")
	uassert.AbortsContains(t, cur, "longer than", func() { SetDescription(cross(cur), id, strings.Repeat("x", MaxDescLen+1)) })
	page := Render(ids)
	uassert.True(t, strings.Contains(page, "# Lisbon trip\n\n*Flat \\<b\\>\\*rent\\*\\</b\\> \\& bills*\n\n"), page)
	h := Render(ids + "/history")
	uassert.True(t, strings.Contains(h, "ada set the name | Lisbon trip |"), h)
	uassert.True(t, strings.Contains(Render(ids+"/csv"), ",setting,ada,,,,,name=Lisbon trip,"))
	SetDescription(cross(cur), id, "")
	uassert.False(t, strings.Contains(Render(ids), "*Flat"))
	uassert.True(t, strings.Contains(Render(ids+"/history"), "ada cleared the description"))

	testing.SetRealm(testing.NewUserRealm(bo))
	uassert.AbortsContains(t, cur, "only the creator or an admin", func() { Rename(cross(cur), id, "mine") })
	uassert.Equal(t, "ok", Audit(id))
}

func TestBudget(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := openFour(cur)
	ids := itoa(id)
	uassert.AbortsContains(t, cur, "invalid amount", func() { SetBudget(cross(cur), id, "lots") })
	SetBudget(cross(cur), id, "100")
	uassert.Equal(t, int64(100_000_000), getKitty(id).Budget)
	AddExpense(cross(cur), id, "50", "", "all", "")
	page := Render(ids)
	uassert.True(t, strings.Contains(page, "**Budget:** 50 of 100 GNOT spent\n\n![Budget](data:image/svg+xml;base64,"), page)
	uassert.False(t, strings.Contains(page, "[!WARNING]"), page)
	uassert.False(t, strings.Contains(page, "[!CAUTION]"), page)

	AddExpense(cross(cur), id, "30", "", "all", "")
	page = Render(ids)
	uassert.True(t, strings.Contains(page, "> [!WARNING] Budget almost spent\n> 80% used, 20 GNOT left."), page)

	AddExpense(cross(cur), id, "30", "", "all", "")
	page = Render(ids)
	uassert.True(t, strings.Contains(page, "> [!CAUTION] Over budget\n> 10 GNOT over the 100 GNOT budget."), page)
	i := strings.Index(page, "![Budget](data:image/svg+xml;base64,")
	j := strings.Index(page[i:], ")")
	raw, err := base64.StdEncoding.DecodeString(page[i+len("![Budget](data:image/svg+xml;base64,") : i+j])
	uassert.NoError(t, err)
	uassert.True(t, strings.Contains(string(raw), ">110%</text>"), string(raw))
	uassert.True(t, strings.Contains(string(raw), `width="570" height="20" rx="3" fill="#e03131"`), string(raw))

	SetBudget(cross(cur), id, "0")
	uassert.False(t, strings.Contains(Render(ids), "**Budget:**"))
	uassert.True(t, strings.Contains(Render(ids+"/history"), "ada cleared the budget"))
	uassert.Equal(t, "ok", Audit(id))
}

func TestRatio(t *testing.T) {
	uassert.Equal(t, int64(80), ratio(80, 100))
	uassert.Equal(t, int64(110), ratio(110, 100))
	uassert.Equal(t, int64(999), ratio(maxInt64, 3))
	uassert.Equal(t, "100%", percent(110, 100))
	uassert.Equal(t, int64(50), ratio(maxInt64/2, maxInt64))
}

func TestDueDate(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := openFour(cur)
	ids := itoa(id)
	day := func(n int) string {
		return time.Now().UTC().Add(time.Duration(n) * 24 * time.Hour).Format("2006-01-02")
	}
	uassert.AbortsContains(t, cur, "invalid date", func() { SetDueDate(cross(cur), id, "20/12/2026") })
	uassert.AbortsContains(t, cur, "in the past", func() { SetDueDate(cross(cur), id, day(-1)) })
	SetDueDate(cross(cur), id, day(0))
	SetDueDate(cross(cur), id, day(8))
	AddExpense(cross(cur), id, "40", "", "all", "")
	page := Render(ids)
	uassert.True(t, strings.Contains(page, "⏰ settle by "), page)
	uassert.True(t, strings.Contains(page, " · 8 days left\n"), page)
	uassert.True(t, strings.Contains(Render(ids+"/history"), "ada set the settle-by date | "+day(8)), "history")

	testing.SkipHeights(9 * 86400 / 5)
	uassert.True(t, strings.Contains(Render(ids), " · **overdue**\n"))
	SetDueDate(cross(cur), id, "")
	uassert.False(t, strings.Contains(Render(ids), "settle by"))
}

func TestUnit(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := openFour(cur)
	ids := itoa(id)
	uassert.AbortsContains(t, cur, "invalid unit", func() { SetUnit(cross(cur), id, "€ euro") })
	uassert.AbortsContains(t, cur, "invalid unit", func() { SetUnit(cross(cur), id, "ELEVENCHARS") })
	SetUnit(cross(cur), id, "EUR")
	before := totalSpent
	AddExpense(cross(cur), id, "40", "", "all", "")
	uassert.Equal(t, before, totalSpent) // the home page sums GNOT kitties only
	uassert.AbortsContains(t, cur, "fixed once money", func() { SetUnit(cross(cur), id, "GNOT") })

	page := Render(ids)
	uassert.True(t, strings.Contains(page, "40 EUR spent"), page)
	uassert.True(t, strings.Contains(page, "**bo** pays **ada** 10 EUR"), page)
	uassert.True(t, strings.Contains(page, "ada: got it in cash"), page)
	uassert.False(t, strings.Contains(page, "func=Settle"), page)
	uassert.False(t, strings.Contains(page, "-func Settle"), page)
	uassert.True(t, strings.Contains(page, "-func RecordPayment"), page)
	uassert.True(t, strings.Contains(Render(ids+"/e/2"), "| Member | Share (EUR) |"))
	u := Render("u/" + string(bo))
	uassert.True(t, strings.Contains(u, "| -10 EUR | pay ada 10 EUR |"), u)
	uassert.True(t, strings.Contains(u, "(GNOT kitties only)"), u)

	testing.SetRealm(testing.NewUserRealm(bo))
	sent := chain.Coins{{"ugnot", 10_000_000}}
	testing.SetOriginSend(sent)
	uassert.AbortsContains(t, cur, "counts in EUR, not GNOT", func() { Settle(cross(cur), id, "ada") })
	testing.SetOriginSend(chain.Coins{})

	testing.SetRealm(testing.NewUserRealm(ada))
	RecordPayment(cross(cur), id, "bo", "10", "cash")
	uassert.True(t, strings.Contains(Render(ids+"/history"), "ada received 10 EUR from bo"))
	uassert.Equal(t, "ok", Audit(id))

	// "gnot" (any case) goes back to the default.
	id2 := openFour(cur)
	SetUnit(cross(cur), id2, "points")
	SetUnit(cross(cur), id2, "gnot")
	uassert.Equal(t, "", getKitty(id2).Unit)
	uassert.Equal(t, "GNOT", getKitty(id2).unit())
}

func TestAdmins(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := openFour(cur)
	ids := itoa(id)
	k := getKitty(id)
	uassert.AbortsContains(t, cur, "has not confirmed", func() { SetAdmin(cross(cur), id, "bo", true) })
	testing.SetRealm(testing.NewUserRealm(bo))
	Confirm(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(ada))
	uassert.AbortsContains(t, cur, "already do everything", func() { SetAdmin(cross(cur), id, "ada", true) })
	uassert.AbortsContains(t, cur, "nothing to change", func() { SetAdmin(cross(cur), id, "bo", false) })
	SetAdmin(cross(cur), id, "bo", true)
	uassert.True(t, k.isAdmin(bo))
	uassert.AbortsContains(t, cur, "nothing to change", func() { SetAdmin(cross(cur), id, "bo", true) })

	testing.SetRealm(testing.NewUserRealm(stranger))
	RequestJoin(cross(cur), id, "st")
	testing.SetRealm(testing.NewUserRealm(bo))
	Approve(cross(cur), id, "st")
	uassert.Equal(t, bo, k.event(k.count).Author) // the join records who approved
	Rename(cross(cur), id, "bo's kitty")
	SetOpenJoin(cross(cur), id, true)
	uassert.AbortsContains(t, cur, "only the creator of kitty", func() { SetAdmin(cross(cur), id, "cy", true) })
	uassert.AbortsContains(t, cur, "only the creator of kitty", func() { TransferCreator(cross(cur), id, "bo") })
	uassert.AbortsContains(t, cur, "only the creator of kitty", func() { Close(cross(cur), id) })

	AddExpense(cross(cur), id, "10", "", "all", "")
	page := Render(ids)
	uassert.True(t, strings.Contains(page, "**bo** [`"+shortAddr(bo)+"`]("+realmLink("u/"+string(bo))+") (admin)"), page)
	uassert.True(t, strings.Contains(Render(ids+"/history"), "ada made bo an admin"))

	testing.SetRealm(testing.NewUserRealm(ada))
	SetAdmin(cross(cur), id, "bo", false)
	uassert.True(t, strings.Contains(Render(ids+"/history"), "ada removed bo as admin"))
	testing.SetRealm(testing.NewUserRealm(bo))
	uassert.AbortsContains(t, cur, "only the creator or an admin", func() { Rename(cross(cur), id, "x") })
	uassert.AbortsContains(t, cur, "only the creator or an admin", func() { AddMember(cross(cur), id, string(di), "") })
	uassert.Equal(t, "ok", Audit(id))
}

func TestTransferCreator(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := openFour(cur)
	k := getKitty(id)
	uassert.AbortsContains(t, cur, "already the creator", func() { TransferCreator(cross(cur), id, "ada") })
	uassert.AbortsContains(t, cur, "neither a member", func() { TransferCreator(cross(cur), id, "nobody") })
	// Someone added by others must accept the membership before taking over.
	uassert.AbortsContains(t, cur, "has not confirmed", func() { TransferCreator(cross(cur), id, "bo") })
	testing.SetRealm(testing.NewUserRealm(bo))
	Confirm(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(ada))
	SetAdmin(cross(cur), id, "bo", true)
	TransferCreator(cross(cur), id, "bo")
	uassert.Equal(t, bo, k.Creator)
	uassert.False(t, k.isAdmin(bo))
	e := k.event(k.count)
	uassert.Equal(t, "creator", e.Field)
	uassert.Equal(t, bo, e.To)
	uassert.AbortsContains(t, cur, "only the creator", func() { SetAdmin(cross(cur), id, "cy", true) })
	uassert.True(t, strings.Contains(Render(itoa(id)+"/history"), "ada handed the creator role to bo"))

	testing.SetRealm(testing.NewUserRealm(bo))
	SetAdmin(cross(cur), id, "ada", true)
	Close(cross(cur), id)
	uassert.AbortsContains(t, cur, "is closed", func() { Rename(cross(cur), id, "x") })
}

func TestOpenJoin(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := openFour(cur)
	ids := itoa(id)
	k := getKitty(id)
	uassert.AbortsContains(t, cur, "already off", func() { SetOpenJoin(cross(cur), id, false) })
	SetOpenJoin(cross(cur), id, true)
	uassert.True(t, strings.Contains(Render(ids), "Open join: you are added at once"))

	testing.SetRealm(testing.NewUserRealm(stranger))
	RequestJoin(cross(cur), id, "st")
	uassert.True(t, k.member(stranger) != nil)
	uassert.Equal(t, 0, len(k.Pending))
	e := k.event(k.count)
	uassert.True(t, e.Kind == KindJoin)
	uassert.Equal(t, stranger, e.Author)
	uassert.AbortsContains(t, cur, "already a member", func() { RequestJoin(cross(cur), id, "") })
	uassert.AbortsContains(t, cur, "only the creator or an admin", func() { SetOpenJoin(cross(cur), id, false) })

	testing.SetRealm(testing.NewUserRealm(ada))
	SetOpenJoin(cross(cur), id, false)
	uassert.True(t, strings.Contains(Render(ids+"/history"), "ada turned open join off"))
	uassert.True(t, strings.Contains(Render(ids), "Ask ada to add you"))
	uassert.Equal(t, "ok", Audit(id))
}
