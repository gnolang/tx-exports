package kitty

import (
	"chain"
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

// Tests for the log's limits and for the abuse cases they guard against.
// The kitty is ada (creator), bo, cy and di (openFour).

func TestReserveTakesOnlyFullPayments(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := openFour(cur)
	e := AddExpense(cross(cur), id, "40", "", "all", "") // bo, cy, di owe ada 10 each
	k := getKitty(id)
	k.count = MaxEvents - reservedEvents
	// Voids and partial payments could be cycled to use up the reserve.
	uassert.AbortsContains(t, cur, "almost full", func() { Void(cross(cur), id, e, "") })
	uassert.AbortsContains(t, cur, "whole amount (10 GNOT)", func() { RecordPayment(cross(cur), id, "bo", "5", "") })
	testing.SetRealm(testing.NewUserRealm(bo))
	uassert.AbortsContains(t, cur, "almost full", func() { Comment(cross(cur), id, e, "hi") })
	testing.SetRealm(testing.NewUserRealm(ada))
	for _, who := range []string{"bo", "cy", "di"} {
		RecordPayment(cross(cur), id, who, "10", "")
	}
	Close(cross(cur), id)
	uassert.Equal(t, "ok", Audit(id))
}

func TestChatLimits(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := openFour(cur)
	e := AddExpense(cross(cur), id, "40", "", "all", "")
	k := getKitty(id)
	testing.SetRealm(testing.NewUserRealm(bo))
	k.member(bo).Chats = MaxChatsPerMember
	uassert.AbortsContains(t, cur, "the most one member can", func() { Comment(cross(cur), id, e, "spam") })
	testing.SetRealm(testing.NewUserRealm(cy))
	Comment(cross(cur), id, e, "still fine") // one member's limit is not everyone's
	// Comments filling the kitty's share do not block disputes.
	k.chats = MaxSocial
	uassert.AbortsContains(t, cur, "comments, acks and nudges", func() { Comment(cross(cur), id, e, "x") })
	Dispute(cross(cur), id, e, "I was not there")
	// Disputes have their own limit per member.
	Resolve(cross(cur), id, e)
	k.member(cy).Disputes = MaxDisputesPerMember
	uassert.AbortsContains(t, cur, "disputes in kitty", func() { Dispute(cross(cur), id, e, "again") })
}

func TestSettingsCapSparesCreatorLevers(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := openFour(cur)
	testing.SetRealm(testing.NewUserRealm(bo))
	Confirm(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(ada))
	k := getKitty(id)
	k.settings = MaxSettings
	uassert.AbortsContains(t, cur, "settings changes", func() { SetHidden(cross(cur), id, true) })
	SetAdmin(cross(cur), id, "bo", true)
	SetOpenJoin(cross(cur), id, true)
	uassert.Equal(t, MaxSettings, k.settings)
	// Admins toggling open join stay capped.
	testing.SetRealm(testing.NewUserRealm(bo))
	uassert.AbortsContains(t, cur, "settings changes", func() { SetOpenJoin(cross(cur), id, false) })
}

func TestAllDashNicknameRefused(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := openFour(cur)
	testing.SetRealm(testing.NewUserRealm(di))
	// "all-bo" would turn a split meant for di into "everyone except bo".
	for _, nick := range []string{"all-bo", "everyone-x"} {
		uassert.AbortsContains(t, cur, "invalid nickname", func() { SetNickname(cross(cur), id, nick) })
	}
	SetNickname(cross(cur), id, "allie") // only the prefixes are reserved
}

func TestLeaveRules(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := openFour(cur)
	e := AddExpense(cross(cur), id, "10", "", "bo", "")
	testing.SetRealm(testing.NewUserRealm(bo))
	Dispute(cross(cur), id, e, "not mine")
	testing.SetRealm(testing.NewUserRealm(ada))
	RecordPayment(cross(cur), id, "bo", "10", "")
	// Leaving drops the leaver's disputes: nobody else could withdraw them.
	testing.SetRealm(testing.NewUserRealm(bo))
	Leave(cross(cur), id)
	uassert.Equal(t, 0, len(getKitty(id).disputes(e)))
	// Coming back needs approval, even with open join.
	testing.SetRealm(testing.NewUserRealm(ada))
	SetOpenJoin(cross(cur), id, true)
	testing.SetRealm(testing.NewUserRealm(bo))
	RequestJoin(cross(cur), id, "")
	uassert.True(t, getKitty(id).member(bo).Left)
	uassert.True(t, getKitty(id).request(bo) != nil)
	// Nobody stays stuck in a closed kitty.
	testing.SetRealm(testing.NewUserRealm(ada))
	Close(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(cy))
	Leave(cross(cur), id)
	uassert.True(t, getKitty(id).member(cy).Left)
}

func TestVoidWindowOnlyGrowsOnceMoneyMoved(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := openFour(cur)
	SetVoidWindow(cross(cur), id, 24) // nothing logged yet
	SetVoidWindow(cross(cur), id, 48)
	AddExpense(cross(cur), id, "4", "", "all", "")
	uassert.AbortsContains(t, cur, "only be made longer", func() { SetVoidWindow(cross(cur), id, 24) })
	SetVoidWindow(cross(cur), id, 96)
	uassert.Equal(t, 96, getKitty(id).voidHours())
}

func TestTextCannotBreakLines(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := openFour(cur)
	page := Render("find?q=zz%0A%0A%3D%3D%3D")
	uassert.False(t, strings.Contains(page, "\n==="), page)
	uassert.AbortsContains(t, cur, "one line", func() { SavePreset(cross(cur), id, "flat", "ada,\n\nbo") })
	// Blank-looking and control characters cannot make a text look empty.
	s, err := cleanText("ㅤ⠀\x00­", 64)
	uassert.NoError(t, err)
	uassert.Equal(t, "", s)
	uassert.AbortsContains(t, cur, "name is required", func() { NewKitty(cross(cur), "ㅤ", "", "") })
}

func TestUnconfirmedChargeCanAlwaysBeVoided(cur realm, t *testing.T) {
	// Anyone can list any address in a kitty and charge it.
	testing.SetRealm(testing.NewUserRealm(stranger))
	id := NewKitty(cross(cur), "trap", "", string(bo))
	e := AddExpense(cross(cur), id, "1000", "", "all", "")
	testing.SkipHeights(1)
	testing.SetRealm(testing.NewUserRealm(bo))
	// Past the window, bo, who never confirmed, can still undo it.
	k := getKitty(id)
	k.event(e).Unix -= 1000 * 3600
	Void(cross(cur), id, e, "never agreed")
	uassert.Equal(t, int64(0), k.balance(bo))
	Leave(cross(cur), id)
	uassert.Equal(t, "ok", Audit(id))
}

func TestAdminMustBeConfirmed(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := openFour(cur)
	uassert.AbortsContains(t, cur, "not confirmed", func() { SetAdmin(cross(cur), id, "bo", true) })
	testing.SetRealm(testing.NewUserRealm(bo))
	Confirm(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(ada))
	SetAdmin(cross(cur), id, "bo", true)
}

func TestActingEndsTheLateVoid(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := openFour(cur)
	e := AddExpense(cross(cur), id, "40", "", "all", "dinner")
	getKitty(id).event(e).Unix -= 1000 * 3600
	// bo acked the dinner: it binds them, as it does everyone confirmed.
	testing.SetRealm(testing.NewUserRealm(bo))
	Ack(cross(cur), id, e)
	uassert.AbortsContains(t, cur, "older than", func() { Void(cross(cur), id, e, "") })
	// Leaving and being added again does not bring the late void back.
	testing.SetRealm(testing.NewUserRealm(cy))
	Confirm(cross(cur), id)
	uassert.AbortsContains(t, cur, "older than", func() { Void(cross(cur), id, e, "") })
}

func TestSettleAllInReserve(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := openFour(cur)
	AddExpense(cross(cur), id, "60", "", "cy", "")
	AddExpense(cross(cur), id, "40", "", "di", "")
	AddExpense(cross(cur), id, "10", "bo", "di", "")
	k := getKitty(id)
	k.count = MaxEvents - reservedEvents
	// di owes 50: the plan may split it, but only whole debts fit now.
	testing.SetRealm(testing.NewUserRealm(di))
	sent := chain.Coins{{"ugnot", 50_000_000}}
	testing.IssueCoins(realmAddr, sent)
	testing.SetOriginSend(sent)
	SettleAll(cross(cur), id)
	testing.SetOriginSend(nil)
	uassert.Equal(t, int64(0), k.balance(di))
}
