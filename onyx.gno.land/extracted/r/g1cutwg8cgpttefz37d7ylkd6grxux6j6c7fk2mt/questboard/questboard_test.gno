package questboard

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

const blocksPerDay = 24 * 60 * 60 / 5

var (
	realmAddr = chain.PackageAddress("gno.land/r/g1cutwg8cgpttefz37d7ylkd6grxux6j6c7fk2mt/questboard")
	alice     = testutils.TestAddress("alice")
	bob       = testutils.TestAddress("bob")
	carol     = testutils.TestAddress("carol")
	dave      = testutils.TestAddress("dave")
)

const (
	questTitle   = "Write a gnoweb theme"
	questDetails = "Make the board look like an old parchment."
)

func resetState() {
	quests = avl.Tree{}
	profiles = avl.Tree{}
	questIDs = seqid.ID(0)
	escrowed = 0
	paidOut = 0
	refunded = 0
	testing.SetOriginSend(nil)
}

func balanceOf(who address) int64 {
	return banker.NewReadonlyBanker().GetCoins(who).AmountOf("ugnot")
}

func sending(amount int64) {
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: amount}})
	testing.IssueCoins(realmAddr, chain.Coins{{Denom: "ugnot", Amount: amount}})
}

func noSend() {
	testing.SetOriginSend(nil)
}

func skipDays(days int64) {
	testing.SkipHeights(days * blocksPerDay)
}

func TestPostQuest(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	sending(1_000_000)
	id := PostQuest(cross(cur), questTitle, questDetails, 7)
	noSend()
	uassert.Equal(t, 1, id)
	uassert.Equal(t, 1, QuestCount())

	title, patron, pot, phase, _, entries := QuestSummary(id)
	uassert.Equal(t, "Write a gnoweb theme", title)
	uassert.Equal(t, alice, patron)
	uassert.Equal(t, int64(1_000_000), pot)
	uassert.Equal(t, "Open", phase)
	uassert.Equal(t, 0, entries)

	esc, paid, ref := Totals()
	uassert.Equal(t, int64(1_000_000), esc)
	uassert.Equal(t, int64(0), paid)
	uassert.Equal(t, int64(0), ref)

	testing.SetRealm(testing.NewUserRealm(bob))
	sending(200_000)
	id2 := PostQuest(cross(cur), questTitle, questDetails, 3)
	noSend()
	uassert.Equal(t, 2, id2)
}

func TestPostQuestValidation(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))

	sending(50_000)
	uassert.AbortsWithMessage(t, cur, ErrRewardTooSmall.Error(), func() { PostQuest(cross(cur), "t", "", 7) })

	sending(1_000_000)
	uassert.AbortsWithMessage(t, cur, ErrEmptyTitle.Error(), func() { PostQuest(cross(cur), "   ", "", 7) })
	uassert.AbortsWithMessage(t, cur, ErrTitleTooLong.Error(), func() { PostQuest(cross(cur), strings.Repeat("x", 81), "", 7) })
	uassert.AbortsWithMessage(t, cur, ErrDetailsTooLong.Error(), func() { PostQuest(cross(cur), "t", strings.Repeat("x", 2001), 7) })
	uassert.AbortsWithMessage(t, cur, ErrInvalidDays.Error(), func() { PostQuest(cross(cur), "t", "", 0) })
	uassert.AbortsWithMessage(t, cur, ErrInvalidDays.Error(), func() { PostQuest(cross(cur), "t", "", 91) })

	testing.SetOriginSend(chain.Coins{{Denom: "foo", Amount: 1_000_000}})
	uassert.AbortsWithMessage(t, cur, ErrOnlyUgnot.Error(), func() { PostQuest(cross(cur), "t", "", 7) })

	noSend()
	uassert.AbortsWithMessage(t, cur, ErrNothingToFund.Error(), func() { PostQuest(cross(cur), "t", "", 7) })
	uassert.Equal(t, 0, QuestCount())
}

func TestFundGrowsPot(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	sending(1_000_000)
	id := PostQuest(cross(cur), questTitle, questDetails, 7)
	noSend()

	testing.SetRealm(testing.NewUserRealm(bob))
	sending(500_000)
	Fund(cross(cur), id)
	sending(250_000)
	Fund(cross(cur), id)
	noSend()

	q := mustGetQuest(id)
	uassert.Equal(t, int64(1_750_000), q.Pot)
	uassert.Equal(t, 2, len(q.Backings))
	uassert.Equal(t, int64(750_000), q.Backings[1].Amount)

	testing.SetRealm(testing.NewUserRealm(carol))
	sending(5_000)
	uassert.AbortsWithMessage(t, cur, ErrFundingTooSmall.Error(), func() { Fund(cross(cur), id) })
	sending(100_000)
	uassert.AbortsWithMessage(t, cur, ErrQuestNotFound.Error(), func() { Fund(cross(cur), 99) })
	noSend()
}

func TestSubmitRules(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	sending(1_000_000)
	id := PostQuest(cross(cur), questTitle, questDetails, 7)
	noSend()

	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, ErrPatronCannotEnter.Error(), func() { Submit(cross(cur), id, "https://example.com", "") })

	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, ErrEmptyProof.Error(), func() { Submit(cross(cur), id, " ", "") })
	uassert.AbortsWithMessage(t, cur, ErrInvalidProof.Error(), func() { Submit(cross(cur), id, "javascript:alert(1)", "") })
	uassert.AbortsWithMessage(t, cur, ErrInvalidProof.Error(), func() { Submit(cross(cur), id, "ftp://x", "") })

	Submit(cross(cur), id, "https://github.com/bob/theme/pull/1", "first try")
	Submit(cross(cur), id, "https://github.com/bob/theme/pull/2", "fixed colors")
	q := mustGetQuest(id)
	uassert.Equal(t, 1, len(q.Submissions))
	uassert.Equal(t, "https://github.com/bob/theme/pull/2", q.Submissions[0].Proof)

	testing.SetRealm(testing.NewUserRealm(carol))
	Submit(cross(cur), id, "https://example.com/carol", "")
	uassert.Equal(t, 2, len(q.Submissions))

	_, _, _, _, _, entries := QuestSummary(id)
	uassert.Equal(t, 2, entries)
	uassert.Equal(t, 1, profileOf(bob).Entries)

	skipDays(8)
	testing.SetRealm(testing.NewUserRealm(dave))
	uassert.AbortsWithMessage(t, cur, ErrDeadlinePassed.Error(), func() { Submit(cross(cur), id, "https://late.example", "") })
}

func TestAwardPaysWinnerAndRanks(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	sending(1_000_000)
	id := PostQuest(cross(cur), questTitle, questDetails, 7)
	noSend()
	testing.SetRealm(testing.NewUserRealm(carol))
	sending(1_000_000)
	Fund(cross(cur), id)
	noSend()

	testing.SetRealm(testing.NewUserRealm(bob))
	Submit(cross(cur), id, "https://github.com/bob/theme/pull/2", "")
	testing.SetRealm(testing.NewUserRealm(dave))
	Submit(cross(cur), id, "https://github.com/dave/theme/pull/1", "")

	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, ErrPatronOnly.Error(), func() { Award(cross(cur), id, bob) })
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, ErrNoSuchEntry.Error(), func() { Award(cross(cur), id, carol) })

	before := balanceOf(bob)
	Award(cross(cur), id, bob)
	uassert.Equal(t, before+2_000_000, balanceOf(bob))

	_, _, pot, phase, _, _ := QuestSummary(id)
	uassert.Equal(t, int64(2_000_000), pot)
	uassert.Equal(t, "Awarded", phase)

	xp, rankTitle, won, earned, _ := ProfileSummary(bob)
	uassert.Equal(t, int64(150), xp)
	uassert.Equal(t, "Apprentice", rankTitle)
	uassert.Equal(t, 1, won)
	uassert.Equal(t, int64(2_000_000), earned)

	_, _, _, _, aliceRenown := ProfileSummary(alice)
	_, _, _, _, carolRenown := ProfileSummary(carol)
	uassert.Equal(t, int64(10), aliceRenown)
	uassert.Equal(t, int64(10), carolRenown)

	esc, paid, _ := Totals()
	uassert.Equal(t, int64(0), esc)
	uassert.Equal(t, int64(2_000_000), paid)

	uassert.AbortsWithMessage(t, cur, ErrQuestClosed.Error(), func() { Award(cross(cur), id, dave) })
	testing.SetRealm(testing.NewUserRealm(dave))
	sending(100_000)
	uassert.AbortsWithMessage(t, cur, ErrQuestClosed.Error(), func() { Fund(cross(cur), id) })
	noSend()
}

func TestAwardDuringJudgingThenWindowCloses(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	sending(1_000_000)
	id := PostQuest(cross(cur), questTitle, questDetails, 2)
	noSend()
	testing.SetRealm(testing.NewUserRealm(bob))
	Submit(cross(cur), id, "https://example.com/bob", "")

	skipDays(3)
	_, _, _, phase, _, _ := QuestSummary(id)
	uassert.Equal(t, "Judging", phase)
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsWithMessage(t, cur, ErrNotRefundable.Error(), func() { Refund(cross(cur), id) })

	skipDays(3)
	_, _, _, phase, _, _ = QuestSummary(id)
	uassert.Equal(t, "Refundable", phase)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, ErrAwardWindowOver.Error(), func() { Award(cross(cur), id, bob) })
}

func TestCancelRefundsEveryBacker(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	sending(1_000_000)
	id := PostQuest(cross(cur), questTitle, questDetails, 7)
	noSend()
	testing.SetRealm(testing.NewUserRealm(carol))
	sending(300_000)
	Fund(cross(cur), id)
	noSend()

	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, ErrPatronOnly.Error(), func() { Cancel(cross(cur), id) })

	aliceBefore := balanceOf(alice)
	carolBefore := balanceOf(carol)
	testing.SetRealm(testing.NewUserRealm(alice))
	Cancel(cross(cur), id)
	uassert.Equal(t, aliceBefore+1_000_000, balanceOf(alice))
	uassert.Equal(t, carolBefore+300_000, balanceOf(carol))

	_, _, _, phase, _, _ := QuestSummary(id)
	uassert.Equal(t, "Cancelled", phase)
	esc, _, ref := Totals()
	uassert.Equal(t, int64(0), esc)
	uassert.Equal(t, int64(1_300_000), ref)
	uassert.AbortsWithMessage(t, cur, ErrQuestClosed.Error(), func() { Cancel(cross(cur), id) })
}

func TestCancelBlockedOnceEntered(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	sending(1_000_000)
	id := PostQuest(cross(cur), questTitle, questDetails, 7)
	noSend()
	testing.SetRealm(testing.NewUserRealm(bob))
	Submit(cross(cur), id, "https://example.com/bob", "")
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, ErrHasEntries.Error(), func() { Cancel(cross(cur), id) })
}

func TestRefundAfterExpiry(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	sending(1_000_000)
	id := PostQuest(cross(cur), questTitle, questDetails, 1)
	noSend()
	testing.SetRealm(testing.NewUserRealm(carol))
	sending(400_000)
	Fund(cross(cur), id)
	noSend()

	testing.SetRealm(testing.NewUserRealm(dave))
	uassert.AbortsWithMessage(t, cur, ErrNotRefundable.Error(), func() { Refund(cross(cur), id) })

	skipDays(2)
	aliceBefore := balanceOf(alice)
	carolBefore := balanceOf(carol)
	testing.SetRealm(testing.NewUserRealm(dave))
	Refund(cross(cur), id)
	uassert.Equal(t, aliceBefore+1_000_000, balanceOf(alice))
	uassert.Equal(t, carolBefore+400_000, balanceOf(carol))
	_, _, _, phase, _, _ := QuestSummary(id)
	uassert.Equal(t, "Refunded", phase)
	uassert.AbortsWithMessage(t, cur, ErrNotRefundable.Error(), func() { Refund(cross(cur), id) })
}

func TestRanks(t *testing.T) {
	uassert.Equal(t, "Tavern Regular", rankFor(0).Title)
	uassert.Equal(t, "Apprentice", rankFor(50).Title)
	uassert.Equal(t, "Journeyman", rankFor(499).Title)
	uassert.Equal(t, "Veteran", rankFor(500).Title)
	uassert.Equal(t, "Legend", rankFor(100_000).Title)
	next, ok := nextRank(60)
	uassert.True(t, ok)
	uassert.Equal(t, "Journeyman", next.Title)
	_, ok = nextRank(5000)
	uassert.False(t, ok)
	uassert.Equal(t, int64(100), winXP(1_000_000))
	uassert.Equal(t, "", patronTitle(0))
	uassert.Equal(t, "Patron", patronTitle(10))
}

func TestGnotFormatting(t *testing.T) {
	uassert.Equal(t, "1 GNOT", gnot(1_000_000))
	uassert.Equal(t, "0.1 GNOT", gnot(100_000))
	uassert.Equal(t, "2.05 GNOT", gnot(2_050_000))
	uassert.Equal(t, "0.000001 GNOT", gnot(1))
}

func TestRender(cur realm, t *testing.T) {
	resetState()
	home := Render("")
	uassert.True(t, strings.Contains(home, "# 🍺 Questboard"))
	uassert.True(t, strings.Contains(home, "The board is empty"))

	testing.SetRealm(testing.NewUserRealm(alice))
	sending(1_000_000)
	id := PostQuest(cross(cur), questTitle, questDetails, 7)
	noSend()
	testing.SetRealm(testing.NewUserRealm(bob))
	Submit(cross(cur), id, "https://github.com/bob/theme/pull/2", "| injected *md*")
	testing.SetRealm(testing.NewUserRealm(alice))
	Award(cross(cur), id, bob)
	testing.SetRealm(testing.NewUserRealm(carol))
	sending(500_000)
	PostQuest(cross(cur), questTitle, questDetails, 5)
	noSend()

	home = Render("")
	uassert.True(t, strings.Contains(home, "Write a gnoweb theme"))
	uassert.True(t, strings.Contains(home, "0.5 GNOT"))
	uassert.True(t, strings.Contains(home, "claimed **1 GNOT**"))
	uassert.True(t, strings.Contains(home, "Apprentice"))

	page := Render("quest/2")
	uassert.True(t, strings.Contains(page, "<gno-form exec=\"Submit\">"))
	uassert.True(t, strings.Contains(page, "func=Fund"))
	uassert.True(t, strings.Contains(page, "Cancel"))

	done := Render("quest/1")
	uassert.True(t, strings.Contains(done, "🏅 Awarded"))
	uassert.False(t, strings.Contains(done, "<gno-form"))
	uassert.False(t, strings.Contains(done, "| injected *md*"))

	profile := Render("u/" + bob.String())
	uassert.True(t, strings.Contains(profile, "Apprentice"))
	uassert.True(t, strings.Contains(profile, "Quests won"))

	uassert.True(t, strings.Contains(Render("leaderboard"), "Hall of heroes"))
	uassert.True(t, strings.Contains(Render("archive"), "Write a gnoweb theme"))
	uassert.True(t, strings.Contains(Render("help"), "Lifecycle"))
	uassert.True(t, strings.Contains(Render("quest/999"), "Quest not found"))
	uassert.True(t, strings.Contains(Render("nope/x"), "Nothing here"))
}
