package kitty

import (
	"chain"
	"chain/banker"
	"encoding/base64"
	"net/url"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	ada      = testutils.TestAddress("ada")
	bo       = testutils.TestAddress("bo")
	cy       = testutils.TestAddress("cy")
	di       = testutils.TestAddress("di")
	stranger = testutils.TestAddress("stranger")

	realmAddr = chain.PackageAddress("gno.land/r/g14gtf8hpxvcle0nz7eeed43vv3ejzmu66lvqw0l/kitty")
)

// Note: testing.SetRealm applies to the calling function's frame, so it is
// called directly in each test (or helper) right before the calls it governs.

func ugnotOf(a address) int64 {
	return banker.NewReadonlyBanker().GetCoin(a, "ugnot")
}

// newNightOut opens the four-person kitty used in the README: ada (creator),
// bo, cy and di.
func newNightOut(cur realm) int {
	testing.SetRealm(testing.NewUserRealm(ada))
	return NewKitty(cross(cur), "Friday night out", "ada",
		string(bo)+":bo, "+string(cy)+":cy,"+string(di)+":di")
}

// nightOutExpenses logs the README's three expenses.
func nightOutExpenses(cur realm, id int) {
	testing.SetRealm(testing.NewUserRealm(ada))
	AddExpense(cross(cur), id, "84", "", "all", "dinner")
	testing.SetRealm(testing.NewUserRealm(bo))
	AddExpense(cross(cur), id, "36.5", "", "ada,bo,cy", "drinks")
	testing.SetRealm(testing.NewUserRealm(cy))
	AddExpense(cross(cur), id, "20", "", "cy:5,di:15", "taxi")
}

func TestNewKitty(cur realm, t *testing.T) {
	id := newNightOut(cur)
	k := getKitty(id)
	uassert.Equal(t, "Friday night out", k.Name)
	uassert.Equal(t, ada, k.Creator)
	uassert.Equal(t, 4, len(k.Members))
	uassert.Equal(t, "ada", k.Members[0].Nickname)
	uassert.Equal(t, di, k.Members[3].Addr)
	uassert.Equal(t, 0, k.EventCount())
	uassert.Equal(t, id, KittyCount())

	testing.SetRealm(testing.NewUserRealm(bo))
	uassert.AbortsContains(t, cur, "name is required", func() { NewKitty(cross(cur), "  ", "", "") })
	uassert.AbortsContains(t, cur, "already a member", func() { NewKitty(cross(cur), "x", "", string(bo)) })
	uassert.AbortsContains(t, cur, "invalid address", func() { NewKitty(cross(cur), "x", "", "g1nope") })
	uassert.AbortsContains(t, cur, "invalid nickname", func() { NewKitty(cross(cur), "x", "Bad Name", "") })
	uassert.AbortsContains(t, cur, "invalid nickname", func() { NewKitty(cross(cur), "x", "g1looksaddr", "") })
	uassert.AbortsContains(t, cur, "already taken", func() {
		NewKitty(cross(cur), "x", "bo", string(cy)+":bo")
	})
	uassert.AbortsContains(t, cur, "longer than", func() { NewKitty(cross(cur), strings.Repeat("n", MaxNameLen+1), "", "") })
	// "me" means the caller in AddExpense, so it cannot be a nickname.
	uassert.AbortsContains(t, cur, "invalid nickname", func() { NewKitty(cross(cur), "x", "me", "") })
	uassert.AbortsContains(t, cur, "invalid nickname", func() { NewKitty(cross(cur), "x", "", string(cy)+":ME") })
	// Bech32 accepts all-uppercase; it is the same account, not a new member.
	uassert.AbortsContains(t, cur, "already a member", func() {
		NewKitty(cross(cur), "x", "", string(cy)+","+strings.ToUpper(string(cy)))
	})
	uassert.AbortsContains(t, cur, "already a member", func() {
		NewKitty(cross(cur), "x", "", " "+strings.ToUpper(string(bo))+" ")
	})

	// The member index lists the kitty for every member.
	uassert.True(t, strings.Contains(Render("u/"+string(di)), "Friday night out"))
	uassert.True(t, strings.Contains(Render("u/"+strings.ToUpper(string(di))), "Friday night out"))
	uassert.Equal(t, "ok", Audit(id))
}

func TestMembers(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := NewKitty(cross(cur), "flat", "", string(bo))

	testing.SetRealm(testing.NewUserRealm(bo))
	uassert.AbortsContains(t, cur, "only the creator", func() { AddMember(cross(cur), id, string(cy), "") })
	uassert.AbortsContains(t, cur, "only the creator", func() { RemoveMember(cross(cur), id, string(ada)) })

	testing.SetRealm(testing.NewUserRealm(ada))
	AddMember(cross(cur), id, string(cy), "cy")
	uassert.Equal(t, 3, len(getKitty(id).Members))
	uassert.AbortsContains(t, cur, "creator cannot be removed", func() { RemoveMember(cross(cur), id, string(ada)) })
	RemoveMember(cross(cur), id, "cy") // by nickname
	uassert.Equal(t, 2, len(getKitty(id).Members))
	uassert.False(t, strings.Contains(Render("u/"+string(cy)), "flat"))

	AddExpense(cross(cur), id, "1", "", "all", "")
	uassert.AbortsContains(t, cur, "before the first expense", func() { RemoveMember(cross(cur), id, string(bo)) })
	// Adding is still allowed; the new member starts at zero.
	AddMember(cross(cur), id, string(di), "")
	uassert.Equal(t, int64(0), getKitty(id).balance(di))

	testing.SetRealm(testing.NewUserRealm(bo))
	SetNickname(cross(cur), id, " BoBo ") // case-insensitive, like everywhere else
	uassert.Equal(t, "bobo", getKitty(id).member(bo).Nickname)
	uassert.AbortsContains(t, cur, "invalid nickname", func() { SetNickname(cross(cur), id, "me") })
	uassert.AbortsContains(t, cur, "invalid nickname", func() { SetNickname(cross(cur), id, "Bad Name") })
	testing.SetRealm(testing.NewUserRealm(di))
	uassert.AbortsContains(t, cur, "already taken", func() { SetNickname(cross(cur), id, "bobo") })
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsContains(t, cur, "not a member", func() { SetNickname(cross(cur), id, "zed") })

	// An empty nickname clears it; labels fall back to the short address.
	testing.SetRealm(testing.NewUserRealm(bo))
	SetNickname(cross(cur), id, "")
	uassert.Equal(t, "", getKitty(id).member(bo).Nickname)
	uassert.Equal(t, shortAddr(bo), getKitty(id).label(bo))

	// Addresses are matched case-insensitively: bo was at -0.5, pays 2 for
	// ada and bo, so ends at +0.5.
	testing.SetRealm(testing.NewUserRealm(ada))
	AddExpense(cross(cur), id, "2", strings.ToUpper(string(bo)), string(ada)+","+strings.ToUpper(string(bo)), "")
	uassert.Equal(t, int64(500_000), getKitty(id).balance(bo))
	uassert.Equal(t, "ok", Audit(id))
}

// A blank name never resolves to a member who has no nickname.
func TestEmptyNames(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	// The creator has no nickname; bo and cy do.
	id := NewKitty(cross(cur), "blanks", "", string(bo)+":bo,"+string(cy)+":cy")
	uassert.AbortsContains(t, cur, "name or address is required", func() { AddExpense(cross(cur), id, "10", "", "*2,bo", "") })
	uassert.AbortsContains(t, cur, "name or address is required", func() { AddExpense(cross(cur), id, "10", "", ":1,bo:9", "") })
	uassert.AbortsContains(t, cur, "name or address is required", func() { RemoveMember(cross(cur), id, "") })
	uassert.AbortsContains(t, cur, "name or address is required", func() { RemoveMember(cross(cur), id, "  ") })
	testing.SetRealm(testing.NewUserRealm(bo))
	uassert.AbortsContains(t, cur, "name or address is required", func() { RecordPayment(cross(cur), id, "", "1", "") })
	uassert.Equal(t, 3, len(getKitty(id).Members))
	uassert.Equal(t, 0, getKitty(id).EventCount())
	uassert.Equal(t, "ok", Audit(id))
}

func TestEqualSplitRemainder(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := NewKitty(cross(cur), "rem", "ada", string(bo)+":bo,"+string(cy)+":cy")
	// 10 ugnot among three: the extra units go to members in kitty order,
	// whatever order the names are typed in.
	eid := AddExpense(cross(cur), id, "10ugnot", "", "cy,bo,ada", "")
	e := getKitty(id).event(eid)
	uassert.Equal(t, 3, len(e.SharedBy))
	uassert.Equal(t, ada, e.SharedBy[0])
	uassert.Equal(t, int64(4), e.ShareAmt[0])
	uassert.Equal(t, int64(3), e.ShareAmt[1])
	uassert.Equal(t, int64(3), e.ShareAmt[2])

	// Subset split, in member order: bo then cy.
	eid = AddExpense(cross(cur), id, "5ugnot", "", "cy,bo", "")
	e = getKitty(id).event(eid)
	uassert.Equal(t, bo, e.SharedBy[0])
	uassert.Equal(t, int64(3), e.ShareAmt[0])
	uassert.Equal(t, int64(2), e.ShareAmt[1])

	// An empty split is an error (every box unticked), never "everyone".
	uassert.AbortsContains(t, cur, "tick at least one person, or write all", func() { AddExpense(cross(cur), id, "3", "", "", "") })
	uassert.AbortsContains(t, cur, "tick at least one person, or write all", func() { AddExpense(cross(cur), id, "3", "", " , ", "") })
	// "all" / "everyone" (any case) split equally among every member.
	for _, w := range []string{"all", " Everyone ", "ALL"} {
		eid = AddExpense(cross(cur), id, "30", "", w, "")
		e = getKitty(id).event(eid)
		uassert.Equal(t, 3, len(e.SharedBy), w)
		for _, amt := range e.ShareAmt {
			uassert.Equal(t, int64(10_000_000), amt, w)
		}
	}
	uassert.Equal(t, "ok", Audit(id))
}

func TestCustomSplit(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := NewKitty(cross(cur), "custom", "ada", string(bo)+":bo")
	eid := AddExpense(cross(cur), id, "12.5", "bo", "ada:10,bo:2.5", "tickets")
	e := getKitty(id).event(eid)
	uassert.Equal(t, bo, e.Payer)
	uassert.Equal(t, ada, e.Author)
	uassert.Equal(t, int64(12_500_000), e.Amount)
	uassert.Equal(t, int64(10_000_000), getKitty(id).balance(bo))
	uassert.Equal(t, int64(-10_000_000), getKitty(id).balance(ada))

	uassert.AbortsContains(t, cur, "add up to", func() { AddExpense(cross(cur), id, "5", "", "ada:1,bo:1", "") })
	uassert.AbortsContains(t, cur, "mix of custom and equal", func() { AddExpense(cross(cur), id, "5", "", "ada:5,bo", "") })
	uassert.AbortsContains(t, cur, "appears twice", func() { AddExpense(cross(cur), id, "2", "", "ada:1,ada:1", "") })
	uassert.AbortsContains(t, cur, "appears twice", func() { AddExpense(cross(cur), id, "2", "", "ada,"+string(ada), "") })
	uassert.AbortsContains(t, cur, "invalid amount", func() { AddExpense(cross(cur), id, "abc", "", "all", "") })
	uassert.AbortsContains(t, cur, "greater than zero", func() { AddExpense(cross(cur), id, "0", "", "all", "") })
	uassert.AbortsContains(t, cur, "longer than", func() {
		AddExpense(cross(cur), id, "1", "", "all", strings.Repeat("x", MaxNoteLen+1))
	})
	uassert.Equal(t, "ok", Audit(id))
}

func TestPermissions(cur realm, t *testing.T) {
	id := newNightOut(cur)
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsContains(t, cur, "not a member", func() { AddExpense(cross(cur), id, "1", "", "all", "") })
	uassert.AbortsContains(t, cur, "not a member", func() { RecordPayment(cross(cur), id, "ada", "1", "") })
	uassert.AbortsContains(t, cur, "not a member", func() { Void(cross(cur), id, 1, "") })
	testing.SetRealm(testing.NewUserRealm(ada))
	uassert.AbortsContains(t, cur, "not a member", func() { AddExpense(cross(cur), id, "1", string(stranger), "all", "") })
	uassert.AbortsContains(t, cur, "not a member", func() { AddExpense(cross(cur), id, "1", "", "ada,"+string(stranger), "") })
	uassert.AbortsContains(t, cur, "neither a member nickname", func() { AddExpense(cross(cur), id, "1", "zed", "all", "") })
	uassert.AbortsContains(t, cur, "not found", func() { AddExpense(cross(cur), 9999, "1", "", "all", "") })
	uassert.AbortsContains(t, cur, "not found", func() { AddExpense(cross(cur), -1, "1", "", "all", "") })
	uassert.AbortsContains(t, cur, "not a member", func() { RemoveMember(cross(cur), id, string(stranger)) })
	uassert.Equal(t, "ok", Audit(id))
}

func TestBalancesAndTransfers(cur realm, t *testing.T) {
	id := newNightOut(cur)
	nightOutExpenses(cur, id)
	k := getKitty(id)
	// Hand-worked: dinner 84/4 = 21 each; drinks 36.5/3 = 12.166667 (ada),
	// 12.166667 (bo), 12.166666 (cy); taxi cy 5, di 15.
	uassert.Equal(t, int64(50_833_333), k.balance(ada))
	uassert.Equal(t, int64(3_333_333), k.balance(bo))
	uassert.Equal(t, int64(-18_166_666), k.balance(cy))
	uassert.Equal(t, int64(-36_000_000), k.balance(di))
	uassert.Equal(t,
		string(ada)+":50833333,"+string(bo)+":3333333,"+string(cy)+":-18166666,"+string(di)+":-36000000",
		Balances(id))
	uassert.Equal(t,
		string(di)+">"+string(ada)+":36000000,"+string(cy)+">"+string(ada)+":14833333,"+string(cy)+">"+string(bo)+":3333333",
		Transfers(id))
	uassert.Equal(t, "ok", Audit(id))
}

func TestVoid(cur realm, t *testing.T) {
	id := newNightOut(cur)
	nightOutExpenses(cur, id)
	testing.SetRealm(testing.NewUserRealm(di))
	Confirm(cross(cur), id) // the window binds members who confirmed
	typo := AddExpense(cross(cur), id, "10", "", "all", "typo")
	uassert.Equal(t, int64(-36_000_000+7_500_000), getKitty(id).balance(di))

	uassert.AbortsContains(t, cur, "no event #99", func() { Void(cross(cur), id, 99, "") })
	uassert.AbortsContains(t, cur, "longer than", func() { Void(cross(cur), id, typo, strings.Repeat("r", MaxNoteLen+1)) })
	Void(cross(cur), id, typo, "wrong amount")
	k := getKitty(id)
	uassert.Equal(t, int64(-36_000_000), k.balance(di)) // back to before
	uassert.Equal(t, typo+1, k.voidOf(typo))
	uassert.Equal(t, "ok", Audit(id))
	uassert.AbortsContains(t, cur, "already voided", func() { Void(cross(cur), id, typo, "") })
	uassert.AbortsContains(t, cur, "cannot be voided", func() { Void(cross(cur), id, typo+1, "") })

	// The voided expense stays in the history, struck through.
	h := Render(itoa(id) + "/history")
	uassert.True(t, strings.Contains(h, "~~di paid 10 GNOT for everyone~~"), h)
	uassert.True(t, strings.Contains(h, "voided #"+itoa(typo)))

	// After 72 hours an expense can no longer be voided.
	testing.SetRealm(testing.NewUserRealm(di))
	late := AddExpense(cross(cur), id, "1", "", "all", "late")
	testing.SkipHeights(72*3600/5 + 1)
	testing.SetRealm(testing.NewUserRealm(di))
	uassert.AbortsContains(t, cur, "older than 72 hours", func() { Void(cross(cur), id, late, "") })

	// Exactly 72 hours later it still can, and the page agrees.
	edge := AddExpense(cross(cur), id, "1", "", "all", "edge")
	testing.SkipHeights(72 * 3600 / 5)
	uassert.True(t, strings.Contains(Render(itoa(id)+"/e/"+itoa(edge)), "Void this"))
	testing.SetRealm(testing.NewUserRealm(di))
	Void(cross(cur), id, edge, "")
	uassert.Equal(t, edge+1, getKitty(id).voidOf(edge))
	uassert.Equal(t, "ok", Audit(id))
}

func TestSettle(cur realm, t *testing.T) {
	id := newNightOut(cur)
	nightOutExpenses(cur, id)

	// di owes ada 36 and sends 40: ada gets 36, di gets 4 back.
	adaBefore, diBefore := ugnotOf(ada), ugnotOf(di)
	testing.SetRealm(testing.NewUserRealm(di))
	sent := chain.Coins{{"ugnot", 40_000_000}}
	testing.IssueCoins(realmAddr, sent) // the coins a real tx would land
	testing.SetOriginSend(sent)
	Settle(cross(cur), id, "ada")
	uassert.Equal(t, adaBefore+36_000_000, ugnotOf(ada))
	uassert.Equal(t, diBefore+4_000_000, ugnotOf(di))
	uassert.Equal(t, int64(0), getKitty(id).balance(di))
	uassert.Equal(t, int64(0), ugnotOf(realmAddr)) // the realm keeps nothing

	// Underpay: cy owes 18.166666 and pays 10 to the first creditor (empty to).
	testing.SetRealm(testing.NewUserRealm(cy))
	sent = chain.Coins{{"ugnot", 10_000_000}}
	testing.IssueCoins(realmAddr, sent)
	testing.SetOriginSend(sent)
	Settle(cross(cur), id, "")
	k := getKitty(id)
	uassert.Equal(t, int64(-8_166_666), k.balance(cy))
	uassert.Equal(t, int64(4_833_333), k.balance(ada))
	uassert.Equal(t, "ok", Audit(id))

	// Errors.
	testing.SetRealm(testing.NewUserRealm(di))
	sent = chain.Coins{{"ugnot", 1}}
	testing.IssueCoins(realmAddr, sent)
	testing.SetOriginSend(sent)
	uassert.AbortsContains(t, cur, "do not owe anything", func() { Settle(cross(cur), id, "") })
	uassert.AbortsContains(t, cur, "do not owe anything to", func() { Settle(cross(cur), id, "bo") })
	testing.SetRealm(testing.NewUserRealm(cy))
	testing.SetOriginSend(sent)
	uassert.AbortsContains(t, cur, "cannot pay yourself", func() { Settle(cross(cur), id, "cy") })
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "attach GNOT", func() { Settle(cross(cur), id, "ada") })
	other := chain.Coins{{"uatom", 5}}
	testing.SetOriginSend(other)
	uassert.AbortsContains(t, cur, "only ugnot", func() { Settle(cross(cur), id, "ada") })
	testing.SetRealm(testing.NewUserRealm(stranger))
	testing.SetOriginSend(sent)
	uassert.AbortsContains(t, cur, "not a member", func() { Settle(cross(cur), id, "ada") })

	// Guards. cy still owes ada 8.166666.
	// (a) Only a direct user call: for a calling realm (or MsgRun), the origin
	// send does not describe coins held by this realm.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/proxy"))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1_000_000}})
	uassert.AbortsContains(t, cur, "Settle must be called directly", func() { Settle(cross(cur), id, "ada") })
	// (b) Coins announced in the origin send but not held by the realm.
	testing.SetRealm(testing.NewUserRealm(cy))
	uassert.True(t, ugnotOf(realmAddr) < 5)
	testing.SetOriginSend(chain.Coins{{"ugnot", 5}})
	uassert.AbortsContains(t, cur, "sent coins not found in the realm", func() { Settle(cross(cur), id, "ada") })
	// (c) A zero amount.
	testing.SetOriginSend(chain.Coins{{"ugnot", 0}})
	uassert.AbortsContains(t, cur, "attach GNOT to the call", func() { Settle(cross(cur), id, "ada") })
	// (d) ugnot mixed with another denom is rejected, not partly forwarded.
	testing.SetOriginSend(chain.Coins{{"ugnot", 1_000_000}, {"uatom", 5}})
	uassert.AbortsContains(t, cur, "only ugnot can be used to settle, got uatom", func() { Settle(cross(cur), id, "ada") })
	uassert.Equal(t, int64(-8_166_666), getKitty(id).balance(cy))
	testing.SetOriginSend(nil)

	// Settlements cannot be voided.
	testing.SetRealm(testing.NewUserRealm(di))
	settleID := 4 // three expenses, then di's settlement
	uassert.True(t, getKitty(id).event(settleID).Kind == KindSettle)
	uassert.AbortsContains(t, cur, "cannot be voided", func() { Void(cross(cur), id, settleID, "") })

	// Pay the rest and everyone is square.
	testing.SetRealm(testing.NewUserRealm(cy))
	sent = chain.Coins{{"ugnot", 8_166_666}}
	testing.IssueCoins(realmAddr, sent)
	testing.SetOriginSend(sent)
	Settle(cross(cur), id, "")
	testing.SetRealm(testing.NewUserRealm(cy))
	sent = chain.Coins{{"ugnot", 3_333_333}}
	testing.IssueCoins(realmAddr, sent)
	testing.SetOriginSend(sent)
	Settle(cross(cur), id, "bo")
	uassert.Equal(t, "", Transfers(id))
	uassert.True(t, strings.Contains(Render(itoa(id)), "All square"))
	uassert.Equal(t, "ok", Audit(id))
	testing.SetOriginSend(nil)
	uassert.Equal(t, "ok", Audit(id))
}

func TestRecordPayment(cur realm, t *testing.T) {
	id := newNightOut(cur)
	nightOutExpenses(cur, id)
	// Only the receiver records, and never more than is owed to them.
	testing.SetRealm(testing.NewUserRealm(bo))
	uassert.AbortsContains(t, cur, "owes you at most 3.333333", func() { RecordPayment(cross(cur), id, "cy", "5", "") })
	uassert.AbortsContains(t, cur, "does not owe you anything", func() { RecordPayment(cross(cur), id, "ada", "1", "") })
	uassert.AbortsContains(t, cur, "from yourself", func() { RecordPayment(cross(cur), id, "bo", "1", "") })
	uassert.AbortsContains(t, cur, "greater than zero", func() { RecordPayment(cross(cur), id, "cy", "0", "") })
	uassert.AbortsContains(t, cur, "longer than", func() {
		RecordPayment(cross(cur), id, "cy", "1", strings.Repeat("x", MaxNoteLen+1))
	})
	uassert.AbortsContains(t, cur, "neither a member nickname", func() { RecordPayment(cross(cur), id, "zed", "1", "") })
	pid := RecordPayment(cross(cur), id, "cy", "3.333333", "cash")
	k := getKitty(id)
	uassert.Equal(t, int64(0), k.balance(bo))
	uassert.Equal(t, int64(-14_833_333), k.balance(cy))
	uassert.Equal(t, "ok", Audit(id))

	// The receiver can void a payment they recorded by mistake.
	Void(cross(cur), id, pid, "it was a transfer to ada")
	uassert.Equal(t, int64(3_333_333), getKitty(id).balance(bo))
	uassert.Equal(t, "ok", Audit(id))
}

func TestEventLimit(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := NewKitty(cross(cur), "full", "", "")
	k := getKitty(id)
	k.count = MaxEvents // pretend the log is full
	uassert.AbortsContains(t, cur, "is full", func() { AddExpense(cross(cur), id, "1", "", "all", "") })
	uassert.AbortsContains(t, cur, "is full", func() { Close(cross(cur), id) })
	// In the reserve only full payments and the close go in.
	k.count = MaxEvents - reservedEvents
	uassert.AbortsContains(t, cur, "only payments of the whole amount", func() {
		AddExpense(cross(cur), id, "1", "", "all", "")
	})
	uassert.AbortsContains(t, cur, "almost full", func() { AddMember(cross(cur), id, string(bo), "") })
	Close(cross(cur), id)
	uassert.Equal(t, MaxEvents-reservedEvents+1, k.count)
	uassert.Equal(t, "ok", Audit(id))
}

func TestRender(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := NewKitty(cross(cur), "Bar | *tab* [x](y)", "ada", string(bo)+":bo")
	home := Render("")
	uassert.True(t, strings.Contains(home, "# Kitty"))
	uassert.True(t, strings.Contains(home, `Bar \| \*tab\* \[x\]\(y\)`), "kitty name must be escaped")

	page := Render(itoa(id))
	uassert.True(t, strings.Contains(page, "Nothing to settle yet"))
	AddExpense(cross(cur), id, "3", "", "all", "a|b <script>")
	page = Render(itoa(id))
	uassert.True(t, strings.Contains(page, "## Who pays whom"))
	uassert.True(t, strings.Contains(page, "**bo** pays **ada** 1.5 GNOT"))
	// The pay button names the creditor by address: a nickname could be
	// renamed (or taken over) between loading the page and signing.
	settleLink := "/r/g14gtf8hpxvcle0nz7eeed43vv3ejzmu66lvqw0l/kitty$help&func=Settle&id=" + itoa(id) + "&to=" + string(ada) + "&.send=1500000ugnot"
	uassert.True(t, strings.Contains(page, `<gno-button href="`+attr(settleLink)+`" label="bo: pay 1.5 GNOT" variant="success" />`), page)
	uassert.True(t, strings.Contains(page, `<gno-form exec="AddExpense">`))
	uassert.True(t, strings.Contains(page, `<gno-input name="splitAmong" type="checkbox" value="bo" checked="true" />`))
	uassert.True(t, strings.Contains(page, "![Balances](data:image/svg+xml;base64,"))
	uassert.True(t, strings.Contains(page, "-pkgpath gno.land/r/g14gtf8hpxvcle0nz7eeed43vv3ejzmu66lvqw0l/kitty -func AddExpense"))
	uassert.True(t, strings.Contains(page, "-func AddExpense -args \""+itoa(id)+"\" -args \"30\" -args \"\" -args \"all\""), "gnokey example splits among all")
	uassert.True(t, strings.Contains(page, "&payer=me&splitAmong=all&note="), "full form prefills all, not an example split")
	uassert.True(t, strings.Contains(page, `a\|b \<script\>`), "notes must be escaped")
	uassert.True(t, strings.Contains(page, "One payment settles everything, the fewest possible."))

	ev := Render(itoa(id) + "/e/1")
	uassert.True(t, strings.Contains(ev, "| bo | 1.5 |"))
	uassert.True(t, strings.Contains(ev, "Void this"))
	// The page names everyone Void accepts (canVoid), not just the author.
	uassert.True(t, strings.Contains(ev, "(the creator), its payer or anyone it charges, until "), ev)
	uassert.True(t, strings.Contains(Render(itoa(id)+"/history"), "an append-only log, and the balances come only from it"))

	uassert.True(t, strings.Contains(Render("999999"), "Kitty not found"))
	uassert.True(t, strings.Contains(Render("12345678901"), "Kitty not found"))
	uassert.True(t, strings.Contains(Render("-1"), "Kitty not found"))
	uassert.True(t, strings.Contains(Render("0"), "Kitty not found"))
	uassert.True(t, strings.Contains(Render(itoa(id)+"/e/42"), "Page not found"))
	uassert.True(t, strings.Contains(Render("nope"), "Page not found"))
	uassert.True(t, strings.Contains(Render("u/"+string(bo)), "pay ada 1.5"))
	uassert.True(t, strings.Contains(Render("u/[bad]"), "not a valid address"))
	uassert.False(t, strings.Contains(Render("u/[bad]"), "# Kitties of [bad]"))
	uassert.Equal(t, "ok", Audit(id))
}

func TestParseAmount(t *testing.T) {
	ok := map[string]int64{
		"12":                    12_000_000,
		"12.5":                  12_500_000,
		" 0.000001 ":            1,
		".5":                    500_000,
		"2500ugnot":             2_500,
		"3 GNOT":                3_000_000,
		"1_000":                 1_000_000_000,
		"1000000000":            1_000_000_000_000_000,
		"999999999.999999":      999_999_999_999_999,
		"1000000000000000ugnot": 1_000_000_000_000_000,
	}
	for in, want := range ok {
		got, err := parseAmount(in)
		uassert.NoError(t, err, in)
		uassert.Equal(t, want, got, in)
	}
	bad := []string{"", "abc", "-1", "1.", "1.2.3", "0.0000001", "0", "0ugnot", "1e5", "1000000001", "1000000000000001ugnot", "12,5", "1000000000.000001", "1000000000.999999"}
	for _, in := range bad {
		_, err := parseAmount(in)
		uassert.Error(t, err, in)
	}
}

func TestSatAdd(t *testing.T) {
	uassert.Equal(t, int64(5), satAdd(2, 3))
	uassert.Equal(t, int64(-1), satAdd(2, -3))
	uassert.Equal(t, maxInt64, satAdd(maxInt64, 1))
	uassert.Equal(t, maxInt64, satAdd(maxInt64-5, 10))
	uassert.Equal(t, maxInt64-1, satAdd(maxInt64, -1))
	uassert.Equal(t, minInt64, satAdd(minInt64, -1))
	uassert.Equal(t, minInt64, satAdd(minInt64+5, -10))
	uassert.Equal(t, int64(-1), satAdd(maxInt64, minInt64))

	// The global total saturates instead of wrapping negative.
	saved := totalSpent
	totalSpent = maxInt64 - 1
	savedCount := totalExpenses
	k := &Kitty{Members: []*Member{{Addr: ada}}}
	k.apply(&Event{Kind: KindExpense, Payer: ada, Amount: 1_000_000_000_000_000}, 1)
	uassert.Equal(t, maxInt64, totalSpent)
	totalSpent, totalExpenses = saved, savedCount
}

func TestFormat(t *testing.T) {
	uassert.Equal(t, "12.5", gnot(12_500_000))
	uassert.Equal(t, "0.000001", gnot(1))
	uassert.Equal(t, "-3", gnot(-3_000_000))
	uassert.Equal(t, "+1.5", signedGNOT(1_500_000))
	uassert.Equal(t, "0", signedGNOT(0))
	uassert.Equal(t, "g1abcd…wxyz", shortAddr(address("g1abcdefghijklmnopqrstuvwxyz")))
	uassert.Equal(t, `a\|b`, md("a|b"))
}

func itoa(n int) string {
	return strings.TrimLeft(key(n), "0")
}

// A full kitty can still be squared and closed: expenses stop at the soft
// cap (MaxEvents - reservedEvents) and the last slots take only full
// payments and the close. It still renders: the kitty page shows only the
// last 10 events, and the history and CSV pages page through the log.
func TestFullKittyRenders(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := NewKitty(cross(cur), "busy", "ada", string(bo)+":bo,"+string(cy)+":cy")
	soft := MaxEvents - reservedEvents
	for i := 0; i < soft; i++ {
		AddExpense(cross(cur), id, "1.000001", "", "all", "round")
	}
	uassert.AbortsContains(t, cur, "only payments of the whole amount", func() {
		AddExpense(cross(cur), id, "1", "", "all", "")
	})
	uassert.AbortsContains(t, cur, "almost full", func() { AddMember(cross(cur), id, string(di), "") })
	uassert.True(t, strings.Contains(Render(itoa(id)), "pays **ada**"))
	k := getKitty(id)
	uassert.True(t, k.balance(bo) < 0)
	uassert.True(t, k.balance(cy) < 0)

	uassert.AbortsContains(t, cur, "whole amount", func() { RecordPayment(cross(cur), id, "bo", "1", "") })
	// Square up with one GNOT settlement and one cash payment, then close.
	owed := k.payable(bo, ada)
	testing.SetRealm(testing.NewUserRealm(bo))
	sent := chain.Coins{{"ugnot", owed}}
	testing.IssueCoins(realmAddr, sent)
	testing.SetOriginSend(sent)
	Settle(cross(cur), id, "ada")
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(ada))
	RecordPayment(cross(cur), id, "cy", gnot(k.payable(cy, ada)), "round")
	uassert.Equal(t, "", Transfers(id))
	Close(cross(cur), id)
	uassert.Equal(t, soft+3, k.count)
	uassert.Equal(t, "ok", Audit(id))
	uassert.AbortsContains(t, cur, "almost full", func() { Reopen(cross(cur), id) })

	page := Render(itoa(id))
	uassert.True(t, strings.Contains(page, "Full history (953 events)"))
	h := Render(itoa(id) + "/history")
	uassert.Equal(t, 98, strings.Count(h, "| round |"), h) // newest: close and the GNOT settlement have no note
	uassert.True(t, strings.Contains(h, "Page 1 of 10 · [older]"), h[len(h)-300:])
	h = Render(itoa(id) + "/history/10")
	uassert.Equal(t, 53, strings.Count(h, "| round |"))
	uassert.True(t, strings.Contains(h, "| [1]("), h[len(h)-400:]) // the oldest event is on the last page
	uassert.True(t, strings.Contains(Render(itoa(id)+"/history/11"), "Page not found"))
	csv1 := Render(itoa(id) + "/csv")
	uassert.True(t, strings.Contains(csv1, "event,time_utc"))
	uassert.True(t, strings.Contains(csv1, "Events 1–100 of 953"))
	uassert.True(t, strings.Contains(csv1, "Page 1 of 10 · [later]"))
	csv10 := Render(itoa(id) + "/csv/10")
	uassert.False(t, strings.Contains(csv10, "event,time_utc"), "only page 1 has the header")
	uassert.True(t, strings.Contains(csv10, "\n953,"))
	uassert.True(t, strings.Contains(Render(itoa(id)+"/csv/11"), "Page not found"))
	uassert.Equal(t, "ok", Audit(id))
}

func TestWeightedSplitAndMe(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := NewKitty(cross(cur), "weights", "ada", string(bo)+":bo,"+string(cy)+":cy")
	// ada counts double (a couple, say): 100 split 2:1:1.
	eid := AddExpense(cross(cur), id, "100", "me", "cy,ada*2,bo", "#food dinner")
	e := getKitty(id).event(eid)
	uassert.Equal(t, ada, e.Payer)
	uassert.Equal(t, ada, e.SharedBy[0]) // kitty order, not typing order
	uassert.Equal(t, int64(50_000_000), e.ShareAmt[0])
	uassert.Equal(t, int64(25_000_000), e.ShareAmt[1])
	uassert.Equal(t, int64(25_000_000), e.ShareAmt[2])
	// 10 ugnot by 1:1:1 -> 4,3,3; 7 ugnot by 3:1 -> 5,2 (largest remainder).
	eid = AddExpense(cross(cur), id, "7ugnot", "", "ada*3,bo", "")
	e = getKitty(id).event(eid)
	uassert.Equal(t, int64(5), e.ShareAmt[0])
	uassert.Equal(t, int64(2), e.ShareAmt[1])

	uassert.AbortsContains(t, cur, "invalid weight", func() { AddExpense(cross(cur), id, "1", "", "ada*0", "") })
	uassert.AbortsContains(t, cur, "invalid weight", func() { AddExpense(cross(cur), id, "1", "", "ada*x", "") })
	uassert.AbortsContains(t, cur, "invalid weight", func() { AddExpense(cross(cur), id, "1", "", "ada*101", "") })
	uassert.AbortsContains(t, cur, "either amounts", func() { AddExpense(cross(cur), id, "1", "", "ada:1*2", "") })
	uassert.Equal(t, "ok", Audit(id))

	page := Render(itoa(id))
	uassert.True(t, strings.Contains(page, "(uneven split)"))
	uassert.True(t, strings.Contains(page, "## Where the money went"))
	uassert.True(t, strings.Contains(page, "🍕 #food]("+realmLink(itoa(id)+"/tag/food")+") | 100 | 100% | 1 |"), page)
	uassert.Equal(t, "ok", Audit(id))
}

func TestJoinFlow(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := NewKitty(cross(cur), "trip", "ada", "")

	testing.SetRealm(testing.NewUserRealm(bo))
	RequestJoin(cross(cur), id, "bo")
	uassert.AbortsContains(t, cur, "already asked", func() { RequestJoin(cross(cur), id, "bo") })
	uassert.AbortsContains(t, cur, "only the creator", func() { Approve(cross(cur), id, "bo") })
	testing.SetRealm(testing.NewUserRealm(cy))
	uassert.AbortsContains(t, cur, "already requested", func() { RequestJoin(cross(cur), id, "bo") })
	uassert.AbortsContains(t, cur, "already taken", func() { RequestJoin(cross(cur), id, "ada") })
	RequestJoin(cross(cur), id, "")
	testing.SetRealm(testing.NewUserRealm(di))
	RequestJoin(cross(cur), id, "di")
	CancelRequest(cross(cur), id)
	uassert.AbortsContains(t, cur, "no join request", func() { CancelRequest(cross(cur), id) })

	page := Render(itoa(id))
	uassert.True(t, strings.Contains(page, "## Asking to join"))
	uassert.True(t, strings.Contains(page, `label="Approve bo (`))

	uassert.AbortsContains(t, cur, "only the creator", func() { Decline(cross(cur), id, "bo") })
	uassert.AbortsContains(t, cur, "invalid nickname", func() { RequestJoin(cross(cur), id, "me") })

	testing.SetRealm(testing.NewUserRealm(ada))
	Approve(cross(cur), id, "bo")
	Decline(cross(cur), id, strings.ToUpper(string(cy))) // any address case
	uassert.AbortsContains(t, cur, "no join request", func() { Approve(cross(cur), id, "zed") })
	k := getKitty(id)
	uassert.Equal(t, 2, len(k.Members))
	uassert.Equal(t, 0, len(k.Pending))
	uassert.True(t, k.event(1).Kind == KindJoin)
	uassert.AbortsContains(t, cur, "cannot be voided", func() { Void(cross(cur), id, 1, "") })
	uassert.True(t, strings.Contains(Render(itoa(id)+"/history"), "bo joined"))

	// A member cannot ask again; a join is not a money event, so members can
	// still be removed before the first expense.
	testing.SetRealm(testing.NewUserRealm(bo))
	uassert.AbortsContains(t, cur, "already a member", func() { RequestJoin(cross(cur), id, "") })
	testing.SetRealm(testing.NewUserRealm(ada))
	RemoveMember(cross(cur), id, "bo")
	uassert.Equal(t, 1, len(getKitty(id).Members))
	uassert.Equal(t, "ok", Audit(id))
}

func TestCloseReopen(cur realm, t *testing.T) {
	id := newNightOut(cur)
	nightOutExpenses(cur, id)
	testing.SetRealm(testing.NewUserRealm(ada))
	uassert.AbortsContains(t, cur, "not settled yet", func() { Close(cross(cur), id) })

	// Everyone pays in cash; each receiver records it.
	RecordPayment(cross(cur), id, "di", "36", "")
	RecordPayment(cross(cur), id, "cy", "14.833333", "")
	testing.SetRealm(testing.NewUserRealm(bo))
	RecordPayment(cross(cur), id, "cy", "3.333333", "")
	uassert.AbortsContains(t, cur, "only the creator", func() { Close(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(ada))
	Close(cross(cur), id)
	uassert.True(t, getKitty(id).Closed)
	uassert.AbortsContains(t, cur, "is closed", func() { AddExpense(cross(cur), id, "1", "", "all", "") })
	uassert.AbortsContains(t, cur, "is closed", func() { Close(cross(cur), id) })
	uassert.AbortsContains(t, cur, "is closed", func() { Void(cross(cur), id, 1, "") })
	uassert.AbortsContains(t, cur, "is closed", func() { RecordPayment(cross(cur), id, "di", "1", "") })
	uassert.AbortsContains(t, cur, "is closed", func() { AddMember(cross(cur), id, string(stranger), "") })
	uassert.AbortsContains(t, cur, "is closed", func() { Approve(cross(cur), id, "zed") })
	uassert.AbortsContains(t, cur, "is closed", func() { SetNickname(cross(cur), id, "boss") })
	uassert.AbortsContains(t, cur, "is closed", func() { RemoveMember(cross(cur), id, "di") })
	// The closed check comes before any coin handling, so no coins are
	// issued here (they would stay in the realm).
	testing.SetRealm(testing.NewUserRealm(di))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1}})
	uassert.AbortsContains(t, cur, "is closed", func() { Settle(cross(cur), id, "ada") })
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsContains(t, cur, "is closed", func() { RequestJoin(cross(cur), id, "") })
	testing.SetRealm(testing.NewUserRealm(bo))
	uassert.AbortsContains(t, cur, "only the creator", func() { Reopen(cross(cur), id) })
	uassert.AbortsContains(t, cur, "is closed", func() { SetNickname(cross(cur), id, "boss") })
	uassert.Equal(t, "bo", getKitty(id).member(bo).Nickname)

	page := Render(itoa(id))
	uassert.True(t, strings.Contains(page, "[!SUCCESS] Closed"))
	uassert.False(t, strings.Contains(page, "## Add an expense"))
	uassert.True(t, strings.Contains(Render(""), "closed ✓"))

	testing.SetRealm(testing.NewUserRealm(ada))
	Reopen(cross(cur), id)
	uassert.AbortsContains(t, cur, "not closed", func() { Reopen(cross(cur), id) })
	AddExpense(cross(cur), id, "4", "", "all", "")
	uassert.Equal(t, "ok", Audit(id))
}

// Kitty shows the true minimum, and says when it beats the greedy plan.
func TestFewestPayments(cur realm, t *testing.T) {
	e := testutils.TestAddress("e")
	testing.SetRealm(testing.NewUserRealm(ada))
	id := NewKitty(cross(cur), "five", "a", string(bo)+":b,"+string(cy)+":c,"+string(di)+":d,"+string(e)+":e")
	// Balances a +8, e +9, b -2, c -7, d -8 (see the settle package doc).
	AddExpense(cross(cur), id, "8", "a", "b:2,c:6", "")
	AddExpense(cross(cur), id, "9", "e", "c:1,d:8", "")
	k := getKitty(id)
	uassert.Equal(t, int64(8_000_000), k.balance(ada))
	uassert.Equal(t, int64(-8_000_000), k.balance(di))
	uassert.Equal(t, 3, len(k.transfers()))
	page := Render(itoa(id))
	uassert.True(t, strings.Contains(page, "3 payments settle everything, the fewest possible (the usual greedy method would need 4)."), page)

	// Settle with an empty `to` pays the first creditor on the plan.
	testing.SetRealm(testing.NewUserRealm(di))
	sent := chain.Coins{{"ugnot", 8_000_000}}
	testing.IssueCoins(realmAddr, sent)
	testing.SetOriginSend(sent)
	Settle(cross(cur), id, "")
	uassert.Equal(t, int64(0), getKitty(id).balance(ada))
	uassert.Equal(t, "ok", Audit(id))
	testing.SetOriginSend(nil)
	uassert.Equal(t, "ok", Audit(id))
}

func TestSplitCalculator(t *testing.T) {
	out := Render("split?paid=ada+84%2C+bo+36.5%2C+cy+20%2C+di")
	uassert.True(t, strings.Contains(out, "| ada | 84 | 35.125 | +48.875 |"), out)
	uassert.True(t, strings.Contains(out, "| di | 0 | 35.125 | -35.125 |"))
	uassert.True(t, strings.Contains(out, "**di** pays **ada** 35.125"))
	uassert.True(t, strings.Contains(out, "the fewest possible"))

	out = Render("split?paid=a+8%2Cb%2Cc%2Cd%2Ce+9%2Cf+4%2Cg+4")
	uassert.True(t, strings.Contains(out, "Who pays whom"))
	uassert.True(t, strings.Contains(Render("split"), "Type who paid what"))
	uassert.True(t, strings.Contains(Render("split?paid=ada+1"), "at least two"))
	uassert.True(t, strings.Contains(Render("split?paid=ada+x%2Cbo"), "Could not read"))
	uassert.True(t, strings.Contains(Render("split?paid=ada%2Cada"), "appears twice"))
	uassert.True(t, strings.Contains(Render("split?paid=ada%2Cbo"), "Nobody paid"))
	uassert.True(t, strings.Contains(Render("split?paid=%3Cb%3E+1%2Cbo"), `\<b\>`), "names are escaped")
}

func TestCSV(cur realm, t *testing.T) {
	id := newNightOut(cur)
	nightOutExpenses(cur, id)
	testing.SetRealm(testing.NewUserRealm(ada))
	AddExpense(cross(cur), id, "1", "", "all", `say "hi", ok`)
	out := Render(itoa(id) + "/csv")
	uassert.True(t, strings.Contains(out, "event,time_utc,block,kind,logged_by,payer,to,amount_ugnot,shares,note,voided_by"))
	uassert.True(t, strings.Contains(out, ",expense,ada,ada,,84000000,ada:21000000 bo:21000000 cy:21000000 di:21000000,dinner,"), out)
	uassert.True(t, strings.Contains(out, `"say ""hi"", ok"`))
	// A note that looks like a formula is prefixed with ' so a spreadsheet
	// shows it as text; the amount and shares columns stay raw.
	AddExpense(cross(cur), id, "4", "", "all", "=1+1")
	AddExpense(cross(cur), id, "2", "", "all", "-x `code`")
	out = Render(itoa(id) + "/csv")
	uassert.True(t, strings.Contains(out, ",expense,ada,ada,,4000000,ada:1000000 bo:1000000 cy:1000000 di:1000000,'=1+1,\n"), out)
	uassert.True(t, strings.Contains(out, ",2000000,ada:500000 bo:500000 cy:500000 di:500000,'-x 'code',\n"), out)
	uassert.Equal(t, "'@a", csvField("@a"))
	uassert.Equal(t, "'+1", csvField("+1"))
	uassert.Equal(t, "\"'\tx,y\"", csvField("\tx,y"))
	uassert.Equal(t, "plain", csvField("plain"))
	uassert.Equal(t, "", csvField(""))
	uassert.Equal(t, "ok", Audit(id))
}

func TestUserPage(cur realm, t *testing.T) {
	id := newNightOut(cur)
	nightOutExpenses(cur, id)
	out := Render("u/" + string(di))
	// di is in kitties from other tests too, so only check the shape here.
	uassert.True(t, strings.Contains(out, " kitties · owes **"), out)
	uassert.True(t, strings.Contains(out, "[pay ada 36]("))
	uassert.Equal(t, "ok", Audit(id))
}

// A pending join request reserves its nickname, and Approve never gets stuck.
func TestNicknameReservation(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := NewKitty(cross(cur), "reserve", "ada", string(cy)+":cy")
	testing.SetRealm(testing.NewUserRealm(bo))
	RequestJoin(cross(cur), id, "Zed")
	uassert.Equal(t, "zed", getKitty(id).Pending[0].Nickname)

	testing.SetRealm(testing.NewUserRealm(cy))
	uassert.AbortsContains(t, cur, "already requested", func() { SetNickname(cross(cur), id, "zed") })
	testing.SetRealm(testing.NewUserRealm(ada))
	uassert.AbortsContains(t, cur, "already requested", func() { AddMember(cross(cur), id, string(di), "zed") })
	Approve(cross(cur), id, strings.ToUpper(string(bo)))
	uassert.Equal(t, "zed", getKitty(id).member(bo).Nickname)

	// Safety net: if a member holds the nickname anyway (state from before
	// reservations existed), the person joins without one.
	testing.SetRealm(testing.NewUserRealm(di))
	RequestJoin(cross(cur), id, "dd")
	getKitty(id).member(cy).Nickname = "dd"
	testing.SetRealm(testing.NewUserRealm(ada))
	Approve(cross(cur), id, string(di))
	k := getKitty(id)
	uassert.Equal(t, "", k.member(di).Nickname)
	uassert.Equal(t, 0, len(k.Pending))
	uassert.Equal(t, "ok", Audit(id))
}

func TestLimits(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := NewKitty(cross(cur), "big", "ada", "")
	for i := 1; i < MaxMembers; i++ {
		AddMember(cross(cur), id, string(testutils.TestAddress("m"+strconv.Itoa(i))), "")
	}
	uassert.Equal(t, MaxMembers, len(getKitty(id).Members))
	uassert.Equal(t, "ok", Audit(id))
	uassert.AbortsContains(t, cur, "at most", func() { AddMember(cross(cur), id, string(bo), "") })
	testing.SetRealm(testing.NewUserRealm(bo))
	uassert.AbortsContains(t, cur, "at most", func() { RequestJoin(cross(cur), id, "") })

	testing.SetRealm(testing.NewUserRealm(ada))
	id = NewKitty(cross(cur), "queue", "ada", "")
	for i := 0; i < MaxPending; i++ {
		testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("p" + strconv.Itoa(i))))
		RequestJoin(cross(cur), id, "")
	}
	testing.SetRealm(testing.NewUserRealm(bo))
	uassert.AbortsContains(t, cur, "open join requests", func() { RequestJoin(cross(cur), id, "") })

	// Adding someone directly clears their pending request.
	testing.SetRealm(testing.NewUserRealm(ada))
	id = NewKitty(cross(cur), "direct", "ada", "")
	testing.SetRealm(testing.NewUserRealm(bo))
	RequestJoin(cross(cur), id, "bo")
	testing.SetRealm(testing.NewUserRealm(ada))
	AddMember(cross(cur), id, string(bo), "")
	uassert.Equal(t, 0, len(getKitty(id).Pending))
	uassert.False(t, strings.Contains(Render(itoa(id)), "## Asking to join"))
	uassert.Equal(t, "ok", Audit(id))
}

// Coins attached to anything but Settle would be trapped in the realm.
func TestNoSend(cur realm, t *testing.T) {
	id := newNightOut(cur)
	nightOutExpenses(cur, id)
	testing.SetRealm(testing.NewUserRealm(ada))
	testing.SetOriginSend(chain.Coins{{"ugnot", 5}})
	uassert.AbortsContains(t, cur, "only Settle takes GNOT", func() { AddExpense(cross(cur), id, "1", "", "all", "") })
	uassert.AbortsContains(t, cur, "only Settle takes GNOT", func() { RecordPayment(cross(cur), id, "di", "1", "") })
	uassert.AbortsContains(t, cur, "only Settle takes GNOT", func() { NewKitty(cross(cur), "x", "", "") })
	uassert.AbortsContains(t, cur, "only Settle takes GNOT", func() { Void(cross(cur), id, 1, "") })
	uassert.AbortsContains(t, cur, "only Settle takes GNOT", func() { Close(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsContains(t, cur, "only Settle takes GNOT", func() { RequestJoin(cross(cur), id, "") })
	testing.SetOriginSend(nil)
	uassert.Equal(t, 3, getKitty(id).EventCount())
	uassert.Equal(t, "ok", Audit(id))
}

// Who may void an expense: whoever logged it, the creator, its payer, and
// anyone it charges. Nobody else.
func TestVoidRights(cur realm, t *testing.T) {
	e := testutils.TestAddress("e")
	testing.SetRealm(testing.NewUserRealm(ada))
	id := NewKitty(cross(cur), "rights", "ada",
		string(bo)+":bo,"+string(cy)+":cy,"+string(di)+":di,"+string(e)+":e")
	// bo logs "cy paid 20 for di" three times; ada is the creator, e is
	// unrelated.
	testing.SetRealm(testing.NewUserRealm(bo))
	first := AddExpense(cross(cur), id, "20", "cy", "di", "wrong")
	second := AddExpense(cross(cur), id, "20", "cy", "di", "wrong")
	third := AddExpense(cross(cur), id, "20", "cy", "di", "wrong")
	uassert.Equal(t, int64(-60_000_000), getKitty(id).balance(di))

	testing.SetRealm(testing.NewUserRealm(e))
	uassert.AbortsContains(t, cur, "can only be voided by the member who logged it, the creator", func() {
		Void(cross(cur), id, first, "")
	})
	testing.SetRealm(testing.NewUserRealm(cy)) // the payer
	Void(cross(cur), id, first, "I never paid that")
	testing.SetRealm(testing.NewUserRealm(ada)) // the creator
	Void(cross(cur), id, second, "")
	testing.SetRealm(testing.NewUserRealm(di)) // the debtor
	Void(cross(cur), id, third, "not mine")
	k := getKitty(id)
	uassert.Equal(t, cy, k.event(k.voidOf(first)).Author)
	uassert.Equal(t, ada, k.event(k.voidOf(second)).Author)
	uassert.Equal(t, di, k.event(k.voidOf(third)).Author)
	uassert.Equal(t, int64(0), k.balance(di))
	uassert.Equal(t, int64(0), k.balance(cy))

	// A recorded payment: only its receiver (who logged it) or the creator,
	// not the payer.
	testing.SetRealm(testing.NewUserRealm(bo))
	AddExpense(cross(cur), id, "10", "", "cy", "")
	pid := RecordPayment(cross(cur), id, "cy", "4", "")
	testing.SetRealm(testing.NewUserRealm(cy))
	uassert.AbortsContains(t, cur, "can only be voided by", func() { Void(cross(cur), id, pid, "") })
	testing.SetRealm(testing.NewUserRealm(ada))
	Void(cross(cur), id, pid, "")
	uassert.Equal(t, int64(-10_000_000), getKitty(id).balance(cy))
	uassert.Equal(t, "ok", Audit(id))
}

// With more than txExactLimit people not square, the page (exact search up
// to pageExactLimit) and a transaction (exact up to txExactLimit) could pick
// different creditors, so Settle with an empty `to` asks you to choose.
func TestSettleDefaultTooManyOpen(cur realm, t *testing.T) {
	e := testutils.TestAddress("e")
	f := testutils.TestAddress("f")
	g := testutils.TestAddress("g")
	h := testutils.TestAddress("h")
	i := testutils.TestAddress("i")
	testing.SetRealm(testing.NewUserRealm(ada))
	id := NewKitty(cross(cur), "nine", "a", string(bo)+":b,"+string(cy)+":c,"+string(di)+":d,"+
		string(e)+":e,"+string(f)+":f,"+string(g)+":g,"+string(h)+":h,"+string(i)+":i")
	// Balances a+8 e+9 f+1 h+3 b-2 c-7 d-8 g-1 i-3.
	AddExpense(cross(cur), id, "8", "a", "b:2,c:6", "")
	AddExpense(cross(cur), id, "9", "e", "c:1,d:8", "")
	AddExpense(cross(cur), id, "1", "f", "g:1", "")
	AddExpense(cross(cur), id, "3", "h", "i:3", "")
	k := getKitty(id)
	want := map[address]int64{ada: 8, e: 9, f: 1, h: 3, bo: -2, cy: -7, di: -8, g: -1, i: -3}
	for a, v := range want {
		uassert.Equal(t, v*1_000_000, k.balance(a))
	}
	uassert.Equal(t, 9, k.openCount())

	testing.SetRealm(testing.NewUserRealm(di))
	sent := chain.Coins{{"ugnot", 8_000_000}}
	testing.IssueCoins(realmAddr, sent)
	testing.SetOriginSend(sent)
	uassert.AbortsContains(t, cur,
		"more than "+strconv.Itoa(txExactLimit)+" people are not square: pick who to pay (use the pay buttons on the kitty page)",
		func() { Settle(cross(cur), id, "") })

	// Naming `to` works: pay the creditor the page shows for d.
	var to address
	for _, tr := range k.transfers() {
		if tr.From == string(di) {
			to = address(tr.To)
		}
	}
	uassert.True(t, to != "")
	uassert.True(t, strings.Contains(Render(itoa(id)), "**d** pays **"+k.label(to)+"**"))
	Settle(cross(cur), id, k.argName(to))
	testing.SetOriginSend(nil)
	uassert.Equal(t, int64(0), k.balance(di))
	uassert.Equal(t, "ok", Audit(id))
}

// Cash is paid in cents: 14.83 for a 14.833333 debt squares it.
func TestCashDust(cur realm, t *testing.T) {
	id := newNightOut(cur)
	nightOutExpenses(cur, id)
	testing.SetRealm(testing.NewUserRealm(ada))
	// The plan says cy pays ada 14.833333 (cy owes 18.166666 in all).
	uassert.True(t, strings.Contains(Transfers(id), string(cy)+">"+string(ada)+":14833333"))
	// More than a cent off is taken as typed, and over the debt it is refused.
	uassert.AbortsContains(t, cur, "owes you at most 18.166666", func() { RecordPayment(cross(cur), id, "cy", "18.2", "") })
	pid := RecordPayment(cross(cur), id, "cy", "14.82", "cash")
	uassert.Equal(t, int64(14_820_000), getKitty(id).event(pid).Amount)
	Void(cross(cur), id, pid, "")
	pid = RecordPayment(cross(cur), id, "cy", "14.83", "cash")
	k := getKitty(id)
	uassert.Equal(t, int64(14_833_333), k.event(pid).Amount)
	uassert.Equal(t, int64(-3_333_333), k.balance(cy)) // only bo's part is left
	RecordPayment(cross(cur), id, "di", "36", "cash")
	// Over by less than a cent rounds down to what is owed, too.
	testing.SetRealm(testing.NewUserRealm(bo))
	pid = RecordPayment(cross(cur), id, "cy", "3.34", "cash")
	uassert.Equal(t, int64(3_333_333), k.event(pid).Amount)
	uassert.Equal(t, int64(0), k.balance(cy))
	uassert.Equal(t, "", Transfers(id))
	testing.SetRealm(testing.NewUserRealm(ada))
	Close(cross(cur), id)
	uassert.True(t, getKitty(id).Closed)
	uassert.Equal(t, "ok", Audit(id))
}

// Voiding an expense after it was settled in GNOT: the books stay
// consistent and the settlement now counts as an overpayment.
func TestVoidAfterSettle(cur realm, t *testing.T) {
	id := newNightOut(cur)
	nightOutExpenses(cur, id)
	k := getKitty(id)
	testing.SetRealm(testing.NewUserRealm(di))
	owed := -k.balance(di)
	sent := chain.Coins{{"ugnot", owed}}
	testing.IssueCoins(realmAddr, sent)
	testing.SetOriginSend(sent)
	Settle(cross(cur), id, "ada")
	testing.SetOriginSend(nil)
	uassert.Equal(t, int64(0), k.balance(di))

	spentBefore, countBefore, kittyBefore := totalSpent, totalExpenses, k.spent
	dinner := k.event(1)
	uassert.Equal(t, "dinner", dinner.Note)
	testing.SetRealm(testing.NewUserRealm(ada))
	Void(cross(cur), id, 1, "split it another way")
	uassert.Equal(t, "ok", Audit(id))

	// di's balance from what is left: their settlement minus their shares of
	// the expenses that still count.
	want := owed
	for n := 2; n <= 3; n++ {
		ev := k.event(n)
		if ev.Payer == di {
			want += ev.Amount
		}
		for _, s := range ev.Shares() {
			if s.Member == di {
				want -= s.Amount
			}
		}
	}
	uassert.Equal(t, want, k.balance(di))
	uassert.True(t, k.balance(di) > 0) // now ada owes di
	uassert.Equal(t, spentBefore-dinner.Amount, totalSpent)
	uassert.Equal(t, countBefore-1, totalExpenses)
	uassert.Equal(t, kittyBefore-dinner.Amount, k.spent)
	uassert.True(t, strings.Contains(Transfers(id), string(ada)+">"+string(di)+":"))
	uassert.Equal(t, "ok", Audit(id))
}

// Audit is an independent check: it replays the log without reading the
// cached balances or the void index, so tampering with either is caught.
func TestAuditDetectsTampering(cur realm, t *testing.T) {
	id := newNightOut(cur)
	nightOutExpenses(cur, id)
	testing.SetRealm(testing.NewUserRealm(cy))
	Void(cross(cur), id, 3, "wrong taxi") // event 4
	k := getKitty(id)
	uassert.Equal(t, "ok", Audit(id))

	// A cached balance.
	m := k.member(bo)
	m.Net += 1
	uassert.True(t, strings.HasPrefix(Audit(id), "mismatch for "+string(bo)+": shown"), Audit(id))
	m.Net -= 1
	uassert.Equal(t, "ok", Audit(id))

	// Moving one ugnot between two members keeps the sum at zero but not the
	// balances.
	k.member(ada).Net += 1
	k.member(di).Net -= 1
	uassert.True(t, strings.HasPrefix(Audit(id), "mismatch for "), Audit(id))
	k.member(ada).Net -= 1
	k.member(di).Net += 1
	uassert.Equal(t, "ok", Audit(id))

	// The total spent.
	k.spent += 5
	uassert.True(t, strings.HasPrefix(Audit(id), "spent mismatch"), Audit(id))
	k.spent -= 5
	uassert.Equal(t, "ok", Audit(id))

	// A bogus void index entry: event 2 is not voided in the log.
	k.voids.Set(key(2), 4)
	uassert.True(t, strings.HasPrefix(Audit(id), "void mismatch"), Audit(id))
	k.voids.Remove(key(2))
	uassert.Equal(t, "ok", Audit(id))

	// The index points at the wrong void event.
	k.voids.Set(key(3), 1)
	uassert.True(t, strings.HasPrefix(Audit(id), "void mismatch for #3"), Audit(id))
	k.voids.Set(key(3), 4)
	uassert.Equal(t, "ok", Audit(id))

	// A void event in the log that does not target an earlier expense or
	// payment.
	v := k.event(4)
	v.Target = 4
	uassert.True(t, strings.HasPrefix(Audit(id), "void mismatch: #4 targets #4"), Audit(id))
	v.Target = 3
	uassert.Equal(t, "ok", Audit(id))
}

// The biggest kitty the realm allows (50 members, the log at the expense
// cap) can still be settled in the reserve, ending at exactly MaxEvents, and
// still audits "ok".
func TestAuditFullBigKitty(cur realm, t *testing.T) {
	members := []string{}
	for i := 1; i < MaxMembers; i++ {
		members = append(members, string(testutils.TestAddress("big"+strconv.Itoa(i))))
	}
	testing.SetRealm(testing.NewUserRealm(ada))
	id := NewKitty(cross(cur), "big and full", "ada", strings.Join(members, ","))
	for i := 0; i < MaxEvents-reservedEvents; i++ {
		AddExpense(cross(cur), id, "1.000001", "", "all", "round")
	}
	k := getKitty(id)
	uassert.Equal(t, MaxMembers, len(k.Members))
	uassert.Equal(t, MaxEvents-reservedEvents, k.count)
	uassert.AbortsContains(t, cur, "almost full", func() { Void(cross(cur), id, 7, "") })
	for _, m := range k.Members[1:] {
		RecordPayment(cross(cur), id, string(m.Addr), gnot(k.payable(m.Addr, ada)), "")
	}
	Close(cross(cur), id)
	uassert.Equal(t, MaxEvents, k.count)
	uassert.Equal(t, "ok", Audit(id))
	uassert.True(t, strings.Contains(Render(itoa(id)), "Full history (1000 events)"))
	uassert.True(t, strings.Contains(Render(itoa(id)+"/history/10"), "| [1]("))
}

// The typed read API returns plain values and copies, and zero values for
// unknown kitties.
func TestReadAPI(cur realm, t *testing.T) {
	id := newNightOut(cur)
	nightOutExpenses(cur, id)

	uassert.True(t, Exists(id))
	uassert.False(t, Exists(0))
	uassert.False(t, Exists(-1))
	uassert.False(t, Exists(KittyCount()+1))

	name, creator, closed, members, events := Info(id)
	uassert.Equal(t, "Friday night out", name)
	uassert.Equal(t, ada, creator)
	uassert.False(t, closed)
	uassert.Equal(t, 4, members)
	uassert.Equal(t, 3, events)
	name, creator, closed, members, events = Info(9999)
	uassert.Equal(t, "", name)
	uassert.Equal(t, address(""), creator)
	uassert.False(t, closed)
	uassert.Equal(t, 0, members)
	uassert.Equal(t, 0, events)

	uassert.True(t, IsMember(id, di))
	uassert.True(t, IsMember(id, address(strings.ToUpper(string(di)))))
	uassert.False(t, IsMember(id, stranger))
	uassert.False(t, IsMember(9999, di))

	// Same numbers as TestBalancesAndTransfers.
	uassert.Equal(t, int64(50_833_333), BalanceOf(id, ada))
	uassert.Equal(t, int64(-36_000_000), BalanceOf(id, di))
	uassert.True(t, BalanceOf(id, stranger) == 0)
	uassert.True(t, BalanceOf(9999, ada) == 0)

	ids := KittiesOf(di)
	uassert.Equal(t, id, ids[len(ids)-1])
	ids[len(ids)-1] = -7 // a copy: the index is untouched
	uassert.Equal(t, id, KittiesOf(di)[len(KittiesOf(di))-1])
	uassert.Equal(t, 0, len(KittiesOf(stranger)))

	to, amt := NextPayment(id, di)
	uassert.Equal(t, ada, to)
	uassert.Equal(t, int64(36_000_000), amt)
	uassert.True(t, strings.Contains(Transfers(id), string(di)+">"+string(ada)+":36000000"))
	to, amt = NextPayment(id, ada) // ada is owed, pays nobody
	uassert.Equal(t, address(""), to)
	uassert.True(t, amt == 0)
	to, amt = NextPayment(9999, di)
	uassert.Equal(t, address(""), to)
	uassert.True(t, amt == 0)
	uassert.Equal(t, "ok", Audit(id))
}

func TestRemovalIsLogged(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := NewKitty(cross(cur), "removal log", "ada", "")
	AddMember(cross(cur), id, string(bo), "bo")
	RemoveMember(cross(cur), id, "bo")
	k := getKitty(id)
	uassert.Equal(t, 2, k.EventCount())
	e := k.event(2)
	uassert.True(t, e.Kind == KindLeave)
	uassert.Equal(t, ada, e.Author)
	uassert.Equal(t, bo, e.Payer)
	uassert.Equal(t, 0, k.money) // a removal moves no money
	hist := Render(itoa(id) + "/history")
	uassert.True(t, strings.Contains(hist, "was removed"), hist)
	uassert.True(t, strings.Contains(Render(itoa(id)+"/e/2"), "was removed"))
	csv := Render(itoa(id) + "/csv")
	uassert.True(t, strings.Contains(csv, ",member removed,ada,"), csv)
	uassert.Equal(t, "ok", Audit(id))

	// Removed members can be added back, and the kitty still works.
	AddMember(cross(cur), id, string(bo), "bo")
	AddExpense(cross(cur), id, "10", "", "all", "")
	uassert.Equal(t, 4, k.EventCount())
	uassert.Equal(t, "ok", Audit(id))
}

func TestSettleRefundShown(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := NewKitty(cross(cur), "refund", "ada", string(bo)+":bo")
	AddExpense(cross(cur), id, "8", "", "all", "") // bo owes ada 4
	testing.SetRealm(testing.NewUserRealm(bo))
	sent := chain.Coins{{"ugnot", 10_000_000}}
	testing.IssueCoins(realmAddr, sent)
	testing.SetOriginSend(sent)
	Settle(cross(cur), id, "ada")
	testing.SetOriginSend(nil)
	e := getKitty(id).event(2)
	uassert.Equal(t, int64(4_000_000), e.Amount)
	uassert.Equal(t, int64(6_000_000), e.Refund)
	hist := Render(itoa(id) + "/history")
	uassert.True(t, strings.Contains(hist, "(6 GNOT refunded)"), hist)
	uassert.True(t, strings.Contains(Render(itoa(id)+"/e/2"), "(6 GNOT refunded)"))
	uassert.Equal(t, "ok", Audit(id))
}

// User text must not become math ($), profile links (@) or decoded
// entities (&) on gnoweb.
func TestMarkdownEscaping(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := NewKitty(cross(cur), "a $x$ @bob & R&amp;D", "ada", string(bo)+":bo")
	want := `a \$x\$ \@bob \& R\&amp;D`
	uassert.True(t, strings.Contains(Render(itoa(id)), "# "+want+"\n"), Render(itoa(id)))
	uassert.True(t, strings.Contains(Render(""), "["+want+"]("), "home page escapes the name")
	uassert.True(t, strings.Contains(Render(itoa(id)+"/history"), "# "+want+" — history"))
	AddExpense(cross(cur), id, "2", "", "all", "pizza $12 for 2$ @admin")
	uassert.True(t, strings.Contains(Render(itoa(id)), `pizza \$12 for 2\$ \@admin`))
	uassert.True(t, strings.Contains(Render(itoa(id)+"/e/1"), `pizza \$12 for 2\$ \@admin`))
}

// The u/ page is paged (20 kitties, newest first), finds addresses typed in
// any case through the home page form, and says "1 kitty".
func TestUserPages(cur realm, t *testing.T) {
	pager := testutils.TestAddress("pager")
	testing.SetRealm(testing.NewUserRealm(ada))
	for i := 1; i <= 25; i++ {
		n := itoa(i)
		if i < 10 {
			n = "0" + n
		}
		NewKitty(cross(cur), "pager kitty "+n, "", string(pager))
	}
	p1 := Render("u/" + string(pager))
	uassert.True(t, strings.Contains(p1, "In 25 kitties · owes **0 GNOT**"), p1)
	uassert.Equal(t, 20, strings.Count(p1, "[pager kitty "))
	uassert.True(t, strings.Contains(p1, "[pager kitty 25]"))
	uassert.True(t, strings.Contains(p1, "[pager kitty 06]"))
	uassert.False(t, strings.Contains(p1, "[pager kitty 05]"))
	uassert.True(t, strings.Contains(p1, "Page 1 of 2 · [older](/r/g14gtf8hpxvcle0nz7eeed43vv3ejzmu66lvqw0l/kitty:u/"+string(pager)+"/2)"), p1)
	uassert.False(t, strings.Contains(p1, "[newer]"))
	p2 := Render("u/" + string(pager) + "/2")
	uassert.Equal(t, 5, strings.Count(p2, "[pager kitty "))
	uassert.True(t, strings.Contains(p2, "[pager kitty 05]"))
	uassert.True(t, strings.Contains(p2, "[pager kitty 01]"))
	uassert.True(t, strings.Contains(p2, "Page 2 of 2 · [newer](/r/g14gtf8hpxvcle0nz7eeed43vv3ejzmu66lvqw0l/kitty:u/"+string(pager)+"/1)"), p2)
	uassert.False(t, strings.Contains(p2, "[older]"))
	uassert.True(t, strings.Contains(Render("u/"+string(pager)+"/3"), "Page not found"))
	uassert.True(t, strings.Contains(Render("u/"+string(pager)+"/0"), "Page not found"))
	uassert.True(t, strings.Contains(Render("u/"+string(pager)+"/x"), "Page not found"))
	uassert.Equal(t, p1, Render("u/"+string(pager)+"/"))

	// One kitty, where the address is owed money: "receive X from Y".
	solo := testutils.TestAddress("solo")
	testing.SetRealm(testing.NewUserRealm(solo))
	id := NewKitty(cross(cur), "solo", "solo", string(ada)+":ada")
	AddExpense(cross(cur), id, "3", "", "all", "")
	page := Render("u/" + string(solo))
	uassert.True(t, strings.Contains(page, "In 1 kitty · owes **0 GNOT** · is owed **1.5 GNOT**"), page)
	uassert.True(t, strings.Contains(page, "| [solo](/r/g14gtf8hpxvcle0nz7eeed43vv3ejzmu66lvqw0l/kitty:"+itoa(id)+") | open | +1.5 GNOT | receive 1.5 from ada |"), page)

	// The home page form sends u?addr=...; case and spaces do not matter.
	home := Render("")
	uassert.True(t, strings.Contains(home, "## Find your kitties"))
	uassert.True(t, strings.Contains(home, "<gno-form path=\"u\">\n  <gno-input name=\"addr\""), home)
	uassert.False(t, strings.Contains(home, ":u/<your address>`"))
	uassert.Equal(t, page, Render("u?addr="+string(solo)))
	uassert.Equal(t, page, Render("u?addr=%20"+strings.ToUpper(string(solo))+"%20"))
	bad := Render("u?addr=nope")
	uassert.True(t, strings.Contains(bad, "[!WARNING]"), bad)
	uassert.True(t, strings.Contains(bad, "not a valid address"))
	uassert.True(t, strings.Contains(bad, `<gno-form path="u">`))
	empty := Render("u")
	uassert.True(t, strings.Contains(empty, "# Find your kitties"), empty)
	uassert.True(t, strings.Contains(empty, `<gno-form path="u">`))
	uassert.Equal(t, empty, Render("u?addr="))
}

// Event, history and CSV pages for every kind of event, and the router's
// edge cases.
func TestEventPages(cur realm, t *testing.T) {
	id := newNightOut(cur)
	nightOutExpenses(cur, id) // events 1-3
	ids := itoa(id)
	ev := func(n int) string { return Render(ids + "/e/" + itoa(n)) }

	// 4: an expense, 5: its void.
	testing.SetRealm(testing.NewUserRealm(di))
	typo := AddExpense(cross(cur), id, "10", "", "all", "typo")
	Void(cross(cur), id, typo, "wrong amount")
	vid := typo + 1
	page := ev(typo)
	// The lead paragraph comes right after the h1, before the back-links.
	lead := "di paid 10 GNOT for everyone: typo, logged on "
	uassert.True(t, strings.Contains(page, "— event #"+itoa(typo)+"\n\n"+lead), page)
	uassert.True(t, strings.Index(page, lead) < strings.Index(page, "[Back to the kitty]"))
	uassert.True(t, strings.Contains(page, "- **Voided** by [event #"+itoa(vid)+"](/r/g14gtf8hpxvcle0nz7eeed43vv3ejzmu66lvqw0l/kitty:"+ids+"/e/"+itoa(vid)+"): wrong amount\n"), page)
	uassert.False(t, strings.Contains(page, "Void this"))
	page = ev(vid)
	uassert.True(t, strings.Contains(page, "voided #"+itoa(typo)+": wrong amount, logged on "), page)
	uassert.True(t, strings.Contains(page, "- **Reason:** wrong amount\n"))
	uassert.False(t, strings.Contains(page, "**Note:**"))
	uassert.False(t, strings.Contains(page, "Void this"))

	// 6: di settles 36 GNOT on-chain with ada.
	testing.SetRealm(testing.NewUserRealm(di))
	sent := chain.Coins{{"ugnot", 36_000_000}}
	testing.IssueCoins(realmAddr, sent)
	testing.SetOriginSend(sent)
	Settle(cross(cur), id, "ada")
	testing.SetOriginSend(nil)
	page = ev(6)
	uassert.True(t, strings.Contains(page, "\n\ndi paid ada 36 GNOT on-chain"), page)
	uassert.False(t, strings.Contains(page, "Void this"))

	// 7: ada records a cash payment from cy; it can still be voided.
	testing.SetRealm(testing.NewUserRealm(ada))
	RecordPayment(cross(cur), id, "cy", "14.833333", "cash")
	page = ev(7)
	uassert.True(t, strings.Contains(page, "\n\nada received 14.833333 GNOT from cy (off-chain)"), page)
	uassert.True(t, strings.Contains(page, "- **Note:** cash\n"))
	uassert.True(t, strings.Contains(page, "Void this"))

	// 8: bo's payment, 9: close, 10: reopen, 11: zed joins.
	testing.SetRealm(testing.NewUserRealm(bo))
	RecordPayment(cross(cur), id, "cy", "3.333333", "")
	testing.SetRealm(testing.NewUserRealm(ada))
	Close(cross(cur), id)
	uassert.False(t, strings.Contains(ev(8), "Void this"), "no voiding on a closed kitty")
	Reopen(cross(cur), id)
	AddMember(cross(cur), id, string(stranger), "zed")
	uassert.True(t, strings.Contains(ev(9), "\n\nkitty closed, everyone square"))
	uassert.True(t, strings.Contains(ev(10), "\n\nkitty reopened"))
	page = ev(11)
	uassert.True(t, strings.Contains(page, "\n\nzed joined"), page)
	uassert.False(t, strings.Contains(page, "Void this"))
	hist := Render(ids + "/history")
	uassert.True(t, strings.Contains(hist, "| kitty closed, everyone square |"), hist)
	uassert.True(t, strings.Contains(hist, "| kitty reopened |"))

	// 12: an expense older than the void window has no button.
	AddExpense(cross(cur), id, "5", "", "all", "old")
	testing.SkipHeights(72*3600/5 + 1)
	uassert.False(t, strings.Contains(ev(12), "Void this"))

	// CSV: the void row names its target, the voided row its void.
	csv := Render(ids + "/csv")
	uassert.True(t, strings.Contains(csv, ",expense,di,di,,10000000,ada:2500000 bo:2500000 cy:2500000 di:2500000,typo,"+itoa(vid)+"\n"), csv)
	uassert.True(t, strings.Contains(csv, ",void,di,,,,,voids #"+itoa(typo)+": wrong amount,\n"), csv)
	uassert.True(t, strings.Contains(csv, ",settled in GNOT,di,di,ada,36000000,,,\n"), csv)

	// Router edges.
	nf := "# Page not found"
	uassert.True(t, strings.Contains(Render(ids+"/history/0"), nf))
	uassert.True(t, strings.Contains(Render(ids+"/history/x"), nf))
	uassert.True(t, strings.Contains(Render(ids+"/history/2"), nf))
	uassert.True(t, strings.Contains(Render(ids+"/csv/x"), nf))
	uassert.True(t, strings.Contains(Render(ids+"/csv/0"), nf))
	uassert.True(t, strings.Contains(Render(ids+"/e/0"), nf))
	uassert.True(t, strings.Contains(Render(ids+"/e/x"), nf))
	uassert.True(t, strings.Contains(Render(ids+"/nope"), nf))
	uassert.True(t, strings.Contains(Render(ids+"/e/1/x"), nf))
	// Leading and trailing slashes are trimmed.
	uassert.Equal(t, Render(ids), Render(ids+"/"))
	uassert.Equal(t, Render(ids), Render("/"+ids+"/"))
	uassert.Equal(t, Render(ids+"/history"), Render(ids+"/history/"))
	uassert.Equal(t, ev(1), Render(ids+"/e/1/"))
	uassert.Equal(t, "ok", Audit(id))
}

// ---------------------------------------------------------------------------
// Page UX

func TestShortAmounts(t *testing.T) {
	cases := map[int64]string{
		0:           "0",
		1_500_000:   "1.5",
		36_000_000:  "36",
		50_166_666:  "≈50.17",
		-13_666_667: "≈-13.67",
		5_000:       "≈0.01",
		4_999:       "≈0",
		12_345:      "≈0.01",
	}
	for u, want := range cases {
		uassert.Equal(t, want, gnotShort(u))
	}
	uassert.Equal(t, "≈+63.83", signedShort(63_833_333))
	uassert.Equal(t, "+2", signedShort(2_000_000))
	uassert.Equal(t, "≈-0.5", signedShort(-499_999))
}

func TestPlanCards(cur realm, t *testing.T) {

	id := newNightOut(cur)
	nightOutExpenses(cur, id)
	k := getKitty(id)
	ts := k.transfers()
	page := Render(itoa(id))
	uassert.True(t, strings.Contains(page, "<gno-columns>\n<gno-frame>\n"), "plan is shown as cards")
	uassert.True(t, strings.Contains(page, "<gno-columns-sep />\n<gno-frame>"))
	uassert.True(t, strings.Contains(page, "prefilled call form"))
	// Short amounts in sentences and labels, exact ones in the call.
	uassert.True(t, strings.Contains(page, "**cy** pays **ada** ≈14.83 GNOT"), page)
	uassert.True(t, strings.Contains(page, `label="cy: pay ≈14.83 GNOT" variant="success"`))
	uassert.True(t, strings.Contains(page, attr("&.send=14833333ugnot")))
	uassert.True(t, strings.Contains(page, attr("&amount=14.833333&note=cash")))
	uassert.True(t, strings.Contains(page, "| ada | 84 | 33.166667 |") || strings.Contains(page, "| 84 | 33.166667 |"), "tables stay exact")

	uassert.True(t, strings.Contains(page, `label="ada: got it in cash" variant="outline"`))
	uassert.Equal(t, 3, len(ts))
}

func TestFirstVisitorAndEmptyKitty(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := NewKitty(cross(cur), "alone", "", "")
	page := Render(itoa(id))
	uassert.True(t, strings.Contains(page, "## Not in this kitty yet?"), page)
	uassert.True(t, strings.Contains(page, `<gno-form exec="RequestJoin">`))
	uassert.True(t, strings.Contains(page, "Members only."))
	uassert.True(t, strings.Contains(page, "Nothing to settle yet. Add the first expense below."))
	uassert.False(t, strings.Contains(page, "## Balances"), "no all-zero table")
	uassert.True(t, strings.Contains(page, "`gno.land/r/g14gtf8hpxvcle0nz7eeed43vv3ejzmu66lvqw0l/kitty:"+itoa(id)+"`"), "the page shows its own path")
	uassert.True(t, strings.Contains(page, "ask to join"))
	// The creator has no nickname: a tip with a SetNickname button.
	uassert.True(t, strings.Contains(page, attr(helpLink("SetNickname", "id", itoa(id), "nickname", ""))+`" label="Set your nickname"`))
	uassert.True(t, strings.Contains(page, `<gno-input name="id" value="`+itoa(id)+`" placeholder="Kitty number" readonly="true" description="Kitty" />`))
	uassert.True(t, strings.Contains(page, `<gno-input name="nickname" placeholder="your nickname" required="true" />`))
	uassert.True(t, strings.Contains(page, "func=RemoveMember"), "members can be removed before money moves")
	uassert.False(t, strings.Contains(page, "Next round"))

	AddExpense(cross(cur), id, "3", "", "all", "")
	page = Render(itoa(id))
	uassert.True(t, strings.Contains(page, "## Balances"))
	uassert.False(t, strings.Contains(page, "func=RemoveMember"))
	uassert.False(t, strings.Contains(page, "Next round"), "nobody owes anything")

	// Closed with no expenses: nothing to add, no join form.
	id2 := NewKitty(cross(cur), "closed early", "ada", "")
	Close(cross(cur), id2)
	page = Render(itoa(id2))
	uassert.False(t, strings.Contains(page, "Add the first expense below"))
	uassert.True(t, strings.Contains(page, "Nothing to settle: no expenses were logged."))
	uassert.False(t, strings.Contains(page, "Not in this kitty yet"))
	uassert.False(t, strings.Contains(page, "Members only."))
}

func TestPendingRequestsOnTop(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := NewKitty(cross(cur), "pending", "ada", "")
	testing.SetRealm(testing.NewUserRealm(bo))
	RequestJoin(cross(cur), id, "bo")
	page := Render(itoa(id))
	ask := strings.Index(page, "## Asking to join")
	uassert.True(t, ask > 0 && ask < strings.Index(page, "## Who pays whom"), "the creator's to-do comes first")
	uassert.True(t, strings.Contains(page, `label="Approve bo (`))
	uassert.True(t, strings.Contains(page, "Only ada (the creator) or an admin can approve."))
	uassert.True(t, strings.Contains(page, attr(helpLink("CancelRequest", "id", itoa(id)))+`" label="Withdraw my request" variant="outline"`))

	testing.SetRealm(testing.NewUserRealm(ada))
	Close(cross(cur), id)
	page = Render(itoa(id))
	uassert.False(t, strings.Contains(page, `label="Approve`), "Approve fails on a closed kitty")
	uassert.True(t, strings.Contains(page, `label="Decline"`))
	uassert.True(t, strings.Contains(page, "Reopen the kitty to approve"))
	uassert.False(t, strings.Contains(page, `<gno-form exec="RequestJoin">`))
	uassert.False(t, strings.Contains(page, "func=RequestJoin"))
	uassert.False(t, strings.Contains(page, "func=Settle"))
	uassert.False(t, strings.Contains(page, "-func Settle"))
	uassert.False(t, strings.Contains(page, "func=AddMember"))
	uassert.False(t, strings.Contains(page, "func=Void"))
	uassert.True(t, strings.Contains(page, "func=Reopen"))
	testing.SetRealm(testing.NewUserRealm(ada))
	Decline(cross(cur), id, "bo") // works while closed
	uassert.Equal(t, 0, len(getKitty(id).Pending))
}

func TestUntaggedSpending(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := NewKitty(cross(cur), "tags", "ada", string(bo)+":bo")
	AddExpense(cross(cur), id, "6", "", "all", "#food lunch")
	AddExpense(cross(cur), id, "4", "", "all", "bus")
	AddExpense(cross(cur), id, "2", "", "all", "#other thing")
	page := Render(itoa(id))
	uassert.True(t, strings.Contains(page, "/tag/food) | 6 | 50% | 1 |"), page)
	uassert.True(t, strings.Contains(page, "| untagged | 4 | 33% | 1 |"))
	uassert.True(t, strings.Contains(page, "/tag/other) | 2 | 17% | 1 |"), "a real #other tag is kept apart")
	uassert.True(t, strings.Contains(page, "Tag an expense by starting its note with `#food`"))

	// Only untagged spending: no tag chart, but the hint.
	id2 := NewKitty(cross(cur), "notags", "ada", string(bo)+":bo")
	AddExpense(cross(cur), id2, "4", "", "all", "bus")
	page = Render(itoa(id2))
	uassert.False(t, strings.Contains(page, "| untagged |"))
	uassert.True(t, strings.Contains(page, "Tag an expense by starting its note with"))
}

func TestChartOverflow(t *testing.T) {
	big := int64(1e17)
	for _, c := range [][2]int64{{big, big}, {big - 1, big}, {1, big}, {big / 3, big}, {maxInt64 / 2, maxInt64}, {5, 10}} {
		p := percent(c[0], c[1])
		n, err := strconv.Atoi(strings.TrimSuffix(p, "%"))
		uassert.NoError(t, err)
		uassert.True(t, n >= 0 && n <= 100, p)
	}
	uassert.Equal(t, "100%", percent(big, big))
	uassert.Equal(t, "50%", percent(big/2, big))
	uassert.Equal(t, "50%", percent(5, 10))
	for _, v := range []int64{0, 1, big / 2, big - 1, big} {
		w := barWidth(v, big, 410)
		uassert.True(t, w >= 0 && w <= 410, strconv.Itoa(w))
	}
	uassert.Equal(t, 410, barWidth(big, big, 410))
	uassert.Equal(t, 205, barWidth(big/2, big, 410))
	uassert.Equal(t, 80, barWidth(1, 2, 160))

	svgOf := func(img string) string {
		i := strings.Index(img, "base64,")
		raw, err := base64.StdEncoding.DecodeString(strings.TrimSuffix(img[i+7:], ")"))
		uassert.NoError(t, err)
		return string(raw)
	}
	tags := svgOf(barChart("tags", []bar{{"#a", big}, {"#b", big - 3}, {"untagged", 7}}, " GNOT"))
	bal := svgOf(balanceChart([]bar{{"a", big}, {"b", -big}, {"c", 1}}))
	for _, svg := range []string{tags, bal} {
		uassert.False(t, strings.Contains(svg, `width="-`), svg)
	}
	uassert.True(t, strings.Contains(tags, `width="410"`), tags)
}

func TestNextRound(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := NewKitty(cross(cur), "pub", "ada", string(bo)+":bo,"+string(cy)+":cy,"+string(di)+":di")
	AddExpense(cross(cur), id, "40", "", "all", "#drinks")
	k := getKitty(id)
	// bo, cy and di all owe 10 and paid nothing: member order picks bo.
	who, ok := k.nextRound(k.stats())
	uassert.True(t, ok)
	uassert.Equal(t, string(bo), string(who))
	// bo pays 2 for himself: still -10, but he has paid more than cy and di.
	AddExpense(cross(cur), id, "2", "bo", "bo:2", "")
	uassert.Equal(t, int64(-10_000_000), k.balance(bo))
	who, _ = k.nextRound(k.stats())
	uassert.Equal(t, string(cy), string(who), "tie goes to whoever paid least, then member order")
	page := Render(itoa(id))
	uassert.True(t, strings.Contains(page, "> [!TIP] Next round's on **cy** (owes 10 GNOT)"), page)
	uassert.True(t, strings.Contains(page, attr(helpLink("AddExpense", "id", itoa(id), "payer", "cy", "splitAmong", "all", "note", "#drinks round"))))
	uassert.True(t, strings.Index(page, "Next round") < strings.Index(page, `<gno-form exec="AddExpense">`))
	// The most negative balance wins over the tie-break.
	AddExpense(cross(cur), id, "1", "", "di", "")
	who, _ = k.nextRound(k.stats())
	uassert.Equal(t, string(di), string(who))
}

func TestSplitCalculatorUX(t *testing.T) {
	split := func(input string) string { return Render("split?paid=" + url.QueryEscape(input)) }

	// The showcase example beats greedy, side by side.
	out := split(splitExample)
	uassert.True(t, strings.Contains(out, "3 payments, the fewest possible. The usual greedy method would need 4."), out)
	uassert.True(t, strings.Contains(out, "**Kitty: 3 payments**"))
	uassert.True(t, strings.Contains(out, "**Greedy: 4 payments**"))
	uassert.True(t, strings.Contains(out, "<gno-columns-sep />"))
	uassert.True(t, strings.Contains(out, "![Balances](data:image/svg+xml;base64,"))
	uassert.True(t, strings.Contains(out, "[Share this result]("+realmLink("split?paid="+url.QueryEscape(splitExample))+")"))
	uassert.True(t, strings.Contains(out, "[Open a kitty]("+helpLink("NewKitty", "name", "Our group", "myNickname", "ada", "members", "")+")"))
	uassert.True(t, strings.Contains(out, "friends join from the kitty page"))
	uassert.True(t, strings.Contains(out, `description="Who paid what: name amount, separated by commas (a name alone paid nothing)"`))
	// A name that is not a valid nickname is not prefilled.
	out = split("Ada 8, bo")
	uassert.True(t, strings.Contains(out, "myNickname=ada&"), "names are lowercased, so ada is valid")
	out = split("2pac 8, bo")
	uassert.True(t, strings.Contains(out, "looks like an amount"))
	out = split("zoë 8, bo")
	uassert.True(t, strings.Contains(out, "myNickname=&"), out)

	// Reflected text is short, has no stray backslashes and cannot close the code span.
	out = split("mary_jane 5 *2 x")
	w := out[strings.Index(out, "[!WARNING]"):]
	uassert.True(t, strings.Contains(w, "Could not read `mary_jane 5 *2 x`"), w)
	uassert.False(t, strings.Contains(w, "\\"), w)
	out = split("send funds to support now please, here is a very long sentence`x, bo")
	w = out[strings.Index(out, "[!WARNING]"):]
	uassert.True(t, strings.Contains(w, "Could not read `send funds to support now plea…`"), w)
	long := strings.Repeat("ada 1, ", 80)
	out = split(long)
	uassert.True(t, strings.Contains(out, "too long"), out)
	uassert.False(t, strings.Contains(out, "ada 1, ada 1"), "a long input is not echoed")

	// A multi-line input is echoed with commas, so resubmitting it works.
	out = split("ada 12\nbo 3")
	uassert.True(t, strings.Contains(out, `value="ada 12, bo 3"`), out)
	uassert.True(t, strings.Contains(split("ada 12, bo 3"), "| ada | 12 | 7.5 | +4.5 |"))

	// Long Unicode names: no byte truncation, no false duplicates.
	e10 := strings.Repeat("é", 10)
	out = split("a" + e10 + " 4, a" + e10 + "x 2")
	uassert.False(t, strings.Contains(out, "appears twice"), out)
	uassert.True(t, strings.Contains(out, "| a"+e10+" | 4 |"), out)
	uassert.True(t, strings.Contains(out, "| a"+e10+"x | 2 |"))
	out = split(strings.Repeat("é", 21) + " 4, bo")
	uassert.True(t, strings.Contains(out, "names are at most 20 characters"), out)
	uassert.True(t, strings.Contains(split("ADA 1, ada 2"), "appears twice"))

	// Decimal commas and zero.
	out = split("ada 84, bo 36,5, cy 20")
	uassert.True(t, strings.Contains(out, "`5` looks like an amount, not a name. Use a dot for decimals (36.5)"), out)
	uassert.False(t, strings.Contains(out, "Who pays whom"))
	out = split("a 8, b 0")
	uassert.True(t, strings.Contains(out, "| b | 0 | 4 | -4 |"), out)
	uassert.True(t, strings.Contains(out, "**b** pays **a** 4"))
	uassert.True(t, strings.Contains(split("a 8, b 0.00"), "**b** pays **a** 4"))
	out = split("ada $10, bo")
	uassert.True(t, strings.Contains(out, "Could not read the amount for ada: invalid amount"), out)
	uassert.True(t, strings.Contains(split("ada 1.1234567, bo"), "at most 6 decimals"))
	uassert.True(t, strings.Contains(Render("split"), "use a dot for decimals"))
}

func TestHomePage(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := NewKitty(cross(cur), "live one", "ada", string(bo)+":bo")
	AddExpense(cross(cur), id, "2", "", "all", "")
	NewKitty(cross(cur), "empty newer one", "ada", "")
	home := Render("")
	uassert.True(t, strings.Contains(home, button(splitLink(splitExample), "Try the calculator (no wallet)", "success")), home)
	uassert.True(t, strings.Contains(home, button(realmLink(itoa(id)), "See a live kitty", "")), "newest kitty with expenses")
	uassert.True(t, strings.Contains(home, `label="Open a kitty" variant="outline"`))
	uassert.True(t, strings.Contains(home, "[Try the example]("+splitLink(splitExample)+")"))
	uassert.True(t, strings.Contains(home, `value="`+splitExample+`"`))
	uassert.True(t, strings.Contains(home, "No wallet, no transaction: the Submit button only loads a results page."))
	uassert.False(t, strings.Contains(home, "### 1. Open"), "column titles stay out of the TOC")
	uassert.True(t, strings.Contains(home, "**1. Open**"))
	uassert.True(t, strings.Contains(home, `description="Your nickname (a-z, 0-9, - and _)" required="true"`))
	uassert.True(t, strings.Contains(home, `description="Friends to add now (optional, address:nickname)"`))
	uassert.True(t, strings.Contains(home, "`u/<your address>`"))
	uassert.True(t, strings.Contains(home, "## Numbers"), "there are kitties")
}

func TestReviewFixes(cur realm, t *testing.T) {
	// Split keywords cannot be taken as nicknames.
	for _, w := range []string{"me", "all", "everyone"} {
		uassert.False(t, validNickname(w), w)
	}
	// The calculator lists the plan once, and says "One payment" for one.
	out := Render("split?paid=ada+10%2Cbo")
	uassert.True(t, strings.Contains(out, "One payment settles everything."), out)
	uassert.False(t, strings.Contains(out, "1 payments"))
	out = Render("split?paid=ada+18%2Cbo+8%2Ccy+3%2Cdi+2%2Ceve+19")
	uassert.True(t, strings.Contains(out, "The usual greedy method would need 4"), out)
	uassert.Equal(t, 1, strings.Count(out, "**di** pays **ada** 8"), "the exact plan is listed once")

	// The user page agrees with the kitty page's (exact) plan.
	e := testutils.TestAddress("e5")
	testing.SetRealm(testing.NewUserRealm(ada))
	id := NewKitty(cross(cur), "five again", "a", string(bo)+":b,"+string(cy)+":c,"+string(di)+":d,"+string(e)+":e")
	AddExpense(cross(cur), id, "8", "a", "b:2,c:6", "")
	AddExpense(cross(cur), id, "9", "e", "c:1,d:8", "")
	user := Render("u/" + string(di))
	uassert.True(t, strings.Contains(user, "[pay a 8]("), user)

	// Members are not greeted with a join prompt above the plan.
	page := Render(itoa(id))
	who := strings.Index(page, "## Who pays whom")
	join := strings.Index(page, "RequestJoin")
	uassert.True(t, who >= 0 && (join < 0 || join > who), "join prompt comes after the plan")
}
