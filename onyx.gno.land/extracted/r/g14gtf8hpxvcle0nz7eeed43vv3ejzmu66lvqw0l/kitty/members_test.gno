package kitty

import (
	"chain"
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

// Tests for Leave, Confirm, SettleAll, the cash plan, receipts and member
// pages. The kitty is ada (creator), bo, cy and di (openFour).

func TestLeave(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := openFour(cur)
	ids := itoa(id)
	e1 := AddExpense(cross(cur), id, "40", "", "all", "dinner") // di owes 10
	uassert.AbortsContains(t, cur, "creator cannot leave", func() { Leave(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(di))
	uassert.AbortsContains(t, cur, "settle up first: your balance is -10 GNOT", func() { Leave(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(ada))
	RecordPayment(cross(cur), id, "di", "10", "cash")
	testing.SetRealm(testing.NewUserRealm(di))
	Leave(cross(cur), id)
	k := getKitty(id)
	uassert.True(t, k.member(di).Left)
	uassert.True(t, k.event(k.count).Kind == KindLeft)
	uassert.False(t, IsMember(id, di))
	for _, x := range KittiesOf(di) {
		uassert.NotEqual(t, id, x)
	}
	_, _, _, n, _ := Info(id)
	uassert.Equal(t, 3, n)
	uassert.AbortsContains(t, cur, "left kitty", func() { AddExpense(cross(cur), id, "1", "", "all", "") })
	uassert.AbortsContains(t, cur, "left kitty", func() { Leave(cross(cur), id) })

	// Out of "all" splits and named splits; voids that would move their
	// balance wait until they rejoin.
	testing.SetRealm(testing.NewUserRealm(ada))
	e2 := AddExpense(cross(cur), id, "30", "", "all", "")
	uassert.Equal(t, 3, len(k.event(e2).SharedBy))
	uassert.AbortsContains(t, cur, "di left kitty", func() { AddExpense(cross(cur), id, "4", "", "ada,di", "") })
	uassert.AbortsContains(t, cur, "they must rejoin", func() { Void(cross(cur), id, e1, "oops") })
	page := Render(ids)
	uassert.True(t, strings.Contains(page, "3 members"), page)
	uassert.True(t, strings.Contains(page, "*left*"), page)
	uassert.False(t, strings.Contains(page, `name="splitAmong" type="checkbox" value="di"`), page)
	uassert.True(t, strings.Contains(Render(ids+"/history"), "di left"))
	uassert.True(t, strings.Contains(Render(ids+"/csv"), ",member left,di,"))
	uassert.Equal(t, "ok", Audit(id))

	// Rejoin by request, keeping the nickname.
	testing.SetRealm(testing.NewUserRealm(di))
	RequestJoin(cross(cur), id, "")
	testing.SetRealm(testing.NewUserRealm(ada))
	Approve(cross(cur), id, string(di))
	uassert.False(t, k.member(di).Left)
	uassert.False(t, k.member(di).Invited)
	uassert.Equal(t, "di", k.member(di).Nickname)
	uassert.True(t, IsMember(id, di))
	uassert.Equal(t, 4, len(k.Members))
	Void(cross(cur), id, e1, "oops")
	uassert.Equal(t, int64(10_000_000), k.balance(di)) // the cash payment remains
	uassert.Equal(t, "ok", Audit(id))
}

func TestConfirm(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := openFour(cur)
	k := getKitty(id)
	uassert.False(t, k.member(ada).Invited)
	uassert.True(t, k.member(bo).Invited)
	page := Render(itoa(id))
	uassert.True(t, strings.Contains(page, "**Members:** **ada**"), page)
	uassert.True(t, strings.Contains(page, "*invited*"), page)
	uassert.True(t, strings.Contains(page, "[confirm you are in]("+helpLink("Confirm", "id", itoa(id))+")"), page)
	uassert.AbortsContains(t, cur, "nothing to confirm", func() { Confirm(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(bo))
	Confirm(cross(cur), id)
	uassert.False(t, k.member(bo).Invited)
	uassert.AbortsContains(t, cur, "nothing to confirm", func() { Confirm(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsContains(t, cur, "not a member", func() { Confirm(cross(cur), id) })
	// Asking to join is consent; being added again by an admin is not.
	RequestJoin(cross(cur), id, "zed")
	testing.SetRealm(testing.NewUserRealm(ada))
	Approve(cross(cur), id, "zed")
	uassert.False(t, k.member(stranger).Invited)
	testing.SetRealm(testing.NewUserRealm(cy))
	Leave(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(ada))
	AddMember(cross(cur), id, string(cy), "")
	uassert.True(t, k.member(cy).Invited)
	uassert.Equal(t, "cy", k.member(cy).Nickname)
}

func TestSettleAll(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := openFour(cur)
	ids := itoa(id)
	AddExpense(cross(cur), id, "20", "", "ada,di", "")
	testing.SetRealm(testing.NewUserRealm(bo))
	AddExpense(cross(cur), id, "20", "", "bo,di", "")
	page := Render(ids)
	uassert.True(t, strings.Contains(page, "di: pay all 2 at once (20 GNOT)"), page)
	uassert.True(t, strings.Contains(page, attr(helpLinkSend("SettleAll", 20_000_000, "id", ids))), page)

	// Underpay: the plan is paid in order as far as the GNOT goes.
	k := getKitty(id)
	adaBefore, boBefore, diBefore := ugnotOf(ada), ugnotOf(bo), ugnotOf(di)
	testing.SetRealm(testing.NewUserRealm(di))
	sent := chain.Coins{{"ugnot", 15_000_000}}
	testing.IssueCoins(realmAddr, sent)
	testing.SetOriginSend(sent)
	uassert.Equal(t, 2, SettleAll(cross(cur), id))
	uassert.Equal(t, int64(-5_000_000), k.balance(di))
	uassert.Equal(t, adaBefore+boBefore+15_000_000, ugnotOf(ada)+ugnotOf(bo))
	// Overpay: the rest comes back, shown on the last payment.
	sent = chain.Coins{{"ugnot", 8_000_000}}
	testing.IssueCoins(realmAddr, sent)
	testing.SetOriginSend(sent)
	testing.SetRealm(testing.NewUserRealm(ada))
	uassert.AbortsContains(t, cur, "do not owe anything", func() { SettleAll(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(di))
	uassert.Equal(t, 1, SettleAll(cross(cur), id))
	uassert.Equal(t, int64(0), k.balance(di))
	uassert.Equal(t, adaBefore+10_000_000, ugnotOf(ada))
	uassert.Equal(t, boBefore+10_000_000, ugnotOf(bo))
	uassert.Equal(t, diBefore+3_000_000, ugnotOf(di))
	uassert.Equal(t, int64(0), ugnotOf(realmAddr))
	uassert.Equal(t, int64(3_000_000), k.event(k.count).Refund)
	uassert.True(t, k.event(k.count).Kind == KindSettle)

	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "attach GNOT", func() { SettleAll(cross(cur), id) })
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/proxy"))
	testing.SetOriginSend(sent)
	uassert.AbortsContains(t, cur, "SettleAll must be called directly", func() { SettleAll(cross(cur), id) })
	testing.SetOriginSend(nil)
	uassert.Equal(t, "ok", Audit(id))
}

func TestCashPlan(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := NewKitty(cross(cur), "cash", "ada", string(bo)+":bo,"+string(cy)+":cy")
	ids := itoa(id)
	uassert.True(t, strings.Contains(Render(ids+"/cash"), "All square"))
	AddExpense(cross(cur), id, "10", "", "all", "")
	page := Render(ids + "/cash")
	uassert.Equal(t, page, Render(ids+"?round=1"))
	uassert.True(t, strings.Contains(Render(ids), "[cash-friendly plan]("+realmLink(ids+"/cash")+")"))
	// ada +6.666666, bo and cy -3.333333: one pays 3.5, the other 3.
	uassert.True(t, strings.Contains(page, "pays **ada** 3.5 GNOT"), page)
	uassert.True(t, strings.Contains(page, "pays **ada** 3 GNOT"), page)
	uassert.True(t, strings.Contains(page, "- ada is still owed 0.166666 GNOT"), page)
	uassert.True(t, strings.Contains(page, "still owes 0.333333 GNOT"), page)
	// The 3.5 payment is recorded as the 3.333333 owed.
	uassert.True(t, strings.Contains(page, "amount=3.333333"), page)
	uassert.False(t, strings.Contains(page, "amount=3.5"), page)
}

func TestReceipt(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := openFour(cur)
	ids := itoa(id)
	e1 := AddExpense(cross(cur), id, "40", "", "all", "")
	p := RecordPayment(cross(cur), id, "bo", "10", "cash at the bar")
	testing.SetRealm(testing.NewUserRealm(cy))
	sent := chain.Coins{{"ugnot", 12_000_000}}
	testing.IssueCoins(realmAddr, sent)
	testing.SetOriginSend(sent)
	Settle(cross(cur), id, "ada")
	testing.SetOriginSend(nil)
	s := getKitty(id).count

	r := Render(ids + "/receipt/" + itoa(s))
	uassert.True(t, strings.Contains(r, "| **From** | cy (`"+string(cy)+"`) |"), r)
	uassert.True(t, strings.Contains(r, "| **Amount** | **10 GNOT** |"), r)
	uassert.True(t, strings.Contains(r, "| **Refunded** | 2 GNOT"), r)
	uassert.True(t, strings.Contains(r, "sent in GNOT through the realm"), r)
	uassert.True(t, strings.Contains(r, "| **Block** |"), r)
	uassert.True(t, strings.Contains(r, ".Audit("+ids+")`"), r)
	uassert.True(t, strings.Contains(Render(ids+"/e/"+itoa(s)), "[printable]("+realmLink(ids+"/receipt/"+itoa(s))+")"))
	rp := Render(ids + "/receipt/" + itoa(p))
	uassert.True(t, strings.Contains(rp, "recorded by the receiver"), rp)
	uassert.True(t, strings.Contains(rp, "cash at the bar"), rp)
	testing.SetRealm(testing.NewUserRealm(ada))
	Void(cross(cur), id, p, "")
	uassert.True(t, strings.Contains(Render(ids+"/receipt/"+itoa(p)), "[!CAUTION] Voided"))
	uassert.True(t, strings.Contains(Render(ids+"/receipt/"+itoa(e1)), "Page not found"))
	uassert.True(t, strings.Contains(Render(ids+"/receipt/99"), "Page not found"))
}

func TestMemberPage(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := openFour(cur)
	ids := itoa(id)
	e1 := AddExpense(cross(cur), id, "40", "", "all", "dinner")
	testing.SetRealm(testing.NewUserRealm(bo))
	AddExpense(cross(cur), id, "8", "", "bo,di", "taxi")
	testing.SetRealm(testing.NewUserRealm(ada))
	RecordPayment(cross(cur), id, "di", "5", "")
	Void(cross(cur), id, e1, "wrong")

	page := Render(ids + "/m/di")
	uassert.Equal(t, page, Render(ids+"/m/"+string(di)))
	uassert.True(t, strings.Contains(page, "# di in expenses"), page)
	uassert.True(t, strings.Contains(page, "Balance **+1 GNOT**"), page) // -10 -4 +5 +10
	// Totals skip the voided dinner.
	uassert.True(t, strings.Contains(page, "| 0 | 4 | 5 | 0 |"), page)
	uassert.True(t, strings.Contains(page, "data:image/svg+xml;base64,"), page)
	uassert.True(t, strings.Contains(page, "| +10 | +1 |"), page) // the void, newest first
	uassert.True(t, strings.Contains(page, "~~ada paid 40 GNOT"), page)
	uassert.Equal(t, getKitty(id).balance(di), int64(1_000_000))
	uassert.True(t, strings.Contains(Render(ids), "[activity]("+realmLink(ids+"/m/di")+")"))
	uassert.True(t, strings.Contains(Render(ids+"/m/cy"), "| -10 | -10 |"))
	uassert.True(t, strings.Contains(Render(ids+"/m/nobody"), "Page not found"))

	// Long activity is capped.
	for i := 0; i < memberRows+2; i++ {
		AddExpense(cross(cur), id, "1", "", "ada,bo", "")
	}
	bp := Render(ids + "/m/bo")
	uassert.True(t, strings.Contains(bp, "The 50 newest of 55"), bp[len(bp)-200:])
}

func TestOwnNicknameConfirms(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := openFour(cur)
	testing.SetRealm(testing.NewUserRealm(bo))
	SetNickname(cross(cur), id, "bobby")
	uassert.False(t, getKitty(id).member(bo).Invited)
}
