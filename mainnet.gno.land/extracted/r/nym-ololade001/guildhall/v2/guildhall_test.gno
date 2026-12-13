package guildhall

import (
	"strconv"
	"strings"
	"testing"

	"chain"
	"chain/banker"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
	"gno.land/p/nym-ololade001/guild/v1"
)

const (
	pkgPath  = "gno.land/r/nym-ololade001/guildhall/v2"
	lease    = int64(600)
	review   = int64(1200)
	baseH    = int64(1000)
	deadline = baseH + 10000
)

var (
	poster = testutils.TestAddress("poster")
	w1     = testutils.TestAddress("w1")
	w2     = testutils.TestAddress("w2")
	w3     = testutils.TestAddress("w3")
	rando  = testutils.TestAddress("rando")
)

func realmAddr() address {
	return chain.PackageAddress(pkgPath)
}

func resetTestState() {
	quests = avl.NewTree()
	active = avl.NewTree()
	profiles = avl.NewTree()
	questSeq = 0
	escrowTotal = 0
	paidTotal = 0
}

func ugnot(amt int64) chain.Coins {
	return chain.NewCoins(chain.NewCoin("ugnot", amt))
}

func balanceOf(a address) int64 {
	return banker.NewReadonlyBanker().GetCoin(a, "ugnot")
}

// NOTE: testing.SetRealm and testing.SetOriginSend only take effect in the
// frame that runs them, so realm calls stay inline in the test bodies.

// assertInvariant checks the escrow invariant: realm balance == escrowTotal.
func assertInvariant(t *testing.T) {
	t.Helper()
	uassert.Equal(t, escrowTotal, balanceOf(realmAddr()))
}

// ── Payment-in ──────────────────────────────────────────────────────────

func TestPostSlots_Rejects(cur realm, t *testing.T) {
	defer resetTestState()
	testing.SetHeight(baseH)
	testing.SetRealm(testing.NewUserRealm(poster))

	// no send at all
	uassert.AbortsContains(t, cur, "attach a positive ugnot", func() {
		PostSlots(cross(cur), "t", "", 3, lease, review, deadline)
	})
	// two coins
	testing.SetOriginSend(ugnot(3000000).Add(chain.NewCoins(chain.NewCoin("foo", 1))))
	uassert.AbortsContains(t, cur, "attach a positive ugnot", func() {
		PostSlots(cross(cur), "t", "", 3, lease, review, deadline)
	})
	// wrong denom
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("foo", 3000000)))
	uassert.AbortsContains(t, cur, "attach a positive ugnot", func() {
		PostSlots(cross(cur), "t", "", 3, lease, review, deadline)
	})
	// zero amount
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 0)))
	uassert.AbortsContains(t, cur, "attach a positive ugnot", func() {
		PostSlots(cross(cur), "t", "", 3, lease, review, deadline)
	})
	// package-level rejection: indivisible total
	testing.SetOriginSend(ugnot(10000001))
	testing.IssueCoins(realmAddr(), ugnot(10000001))
	uassert.AbortsContains(t, cur, guild.ErrRewardNotDivisible.Error(), func() {
		PostSlots(cross(cur), "t", "", 3, lease, review, deadline)
	})
}

func TestPostContest_Rejects(cur realm, t *testing.T) {
	defer resetTestState()
	testing.SetHeight(baseH)
	testing.SetRealm(testing.NewUserRealm(poster))

	uassert.AbortsContains(t, cur, "attach a positive ugnot", func() {
		PostContest(cross(cur), "t", "", 3, review, deadline)
	})
	testing.SetOriginSend(ugnot(100).Add(chain.NewCoins(chain.NewCoin("foo", 1))))
	uassert.AbortsContains(t, cur, "attach a positive ugnot", func() {
		PostContest(cross(cur), "t", "", 3, review, deadline)
	})
	testing.SetOriginSend(ugnot(5000000))
	testing.IssueCoins(realmAddr(), ugnot(5000000))
	uassert.AbortsContains(t, cur, guild.ErrInvalidMaxEntries.Error(), func() {
		PostContest(cross(cur), "t", "", 25, review, deadline)
	})
}

func TestPostSlots_Happy(cur realm, t *testing.T) {
	defer resetTestState()
	testing.SetHeight(baseH)
	total := int64(9000000)
	testing.IssueCoins(realmAddr(), ugnot(total))
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(ugnot(total))
	id := PostSlots(cross(cur), "Three short tasks", "spec", 3, lease, review, deadline)
	uassert.Equal(t, uint64(1), id)
	uassert.Equal(t, total, escrowTotal)
	uassert.Equal(t, 1, active.Size())
	assertInvariant(t)

	q := mustSlots(id)
	uassert.Equal(t, int64(3000000), q.Share())
	uassert.Equal(t, 3, q.SlotCount())
	uassert.Equal(t, poster, q.Poster())
	p := findProfile(poster)
	urequire.NotNil(t, p)
	uassert.Equal(t, 1, p.Posted)
}

// ── Slots flow ──────────────────────────────────────────────────────────

func TestSlots_FullFlow(cur realm, t *testing.T) {
	defer resetTestState()
	testing.SetHeight(baseH)
	total := int64(9000000)
	testing.IssueCoins(realmAddr(), ugnot(total))
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(ugnot(total))
	id := PostSlots(cross(cur), "q", "", 3, lease, review, deadline)

	// three workers claim slots 0,1,2
	for i, w := range []address{w1, w2, w3} {
		_ = i
		testing.SetRealm(testing.NewUserRealm(w))
		Claim(cross(cur), id)
	}
	q := mustSlots(id)
	uassert.Equal(t, w1.String(), q.Slot(0).Worker.String())
	uassert.Equal(t, w2.String(), q.Slot(1).Worker.String())
	uassert.Equal(t, w3.String(), q.Slot(2).Worker.String())

	// all submit
	for _, w := range []address{w1, w2, w3} {
		testing.SetRealm(testing.NewUserRealm(w))
		Submit(cross(cur), id, "https://proof.example/"+w.String(), "")
	}

	// accept slot 0
	testing.SetRealm(testing.NewUserRealm(poster))
	Accept(cross(cur), id, 0)
	uassert.Equal(t, int64(3000000), balanceOf(w1))
	assertInvariant(t)

	// reject slot 1 inside review -> back to free, no refund while open
	testing.SetRealm(testing.NewUserRealm(poster))
	Reject(cross(cur), id, 1, "not good enough")
	uassert.Equal(t, "free", q.Slot(1).Status.String())
	uassert.Equal(t, int64(6000000), escrowTotal)
	assertInvariant(t)

	// auto-payout slot 2 after the review window lapses
	testing.SetHeight(baseH + review + 1)
	testing.SetRealm(testing.NewUserRealm(w3))
	ClaimPayout(cross(cur), id)
	uassert.Equal(t, int64(3000000), balanceOf(w3))
	uassert.Equal(t, "paid", q.Slot(2).Status.String())
	assertInvariant(t)

	// the freed slot can be claimed again
	testing.SetRealm(testing.NewUserRealm(rando))
	Claim(cross(cur), id)
	uassert.Equal(t, rando.String(), q.Slot(1).Worker.String())

	wp := findProfile(w3)
	uassert.Equal(t, 1, wp.AutoAccepted)
	wp = findProfile(w1)
	uassert.Equal(t, 1, wp.Accepted)
}

func TestSlots_WrongKind(cur realm, t *testing.T) {
	defer resetTestState()
	testing.SetHeight(baseH)
	total := int64(5000000)
	testing.IssueCoins(realmAddr(), ugnot(total))
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(ugnot(total))
	contestID := PostContest(cross(cur), "c", "", 3, review, deadline)
	testing.IssueCoins(realmAddr(), ugnot(total))
	testing.SetOriginSend(ugnot(total))
	slotsID := PostSlots(cross(cur), "s", "", 1, lease, review, deadline)

	testing.SetRealm(testing.NewUserRealm(w1))
	uassert.AbortsContains(t, cur, "wrong quest kind", func() {
		Claim(cross(cur), contestID)
	})
	uassert.AbortsContains(t, cur, "wrong quest kind", func() {
		Accept(cross(cur), contestID, 0)
	})
	uassert.AbortsContains(t, cur, "wrong quest kind", func() {
		Reject(cross(cur), contestID, 0, "x")
	})
	uassert.AbortsContains(t, cur, "wrong quest kind", func() {
		Award(cross(cur), slotsID, 0)
	})
	uassert.AbortsContains(t, cur, "wrong quest kind", func() {
		Disqualify(cross(cur), slotsID, 0, "x")
	})
}

func TestSlots_RejectRefundsAfterDeadline(cur realm, t *testing.T) {
	defer resetTestState()
	testing.SetHeight(baseH)
	total := int64(3000000)
	testing.IssueCoins(realmAddr(), ugnot(total))
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(ugnot(total))
	id := PostSlots(cross(cur), "q", "", 1, lease, review, deadline)

	testing.SetHeight(deadline - lease - 10)
	testing.SetRealm(testing.NewUserRealm(w1))
	Claim(cross(cur), id)
	Submit(cross(cur), id, "https://p", "")

	// reject after deadline but inside review -> share back to poster
	testing.SetHeight(deadline - lease - 10 + review - 50)
	testing.SetRealm(testing.NewUserRealm(poster))
	before := balanceOf(poster)
	Reject(cross(cur), id, 0, "no")
	uassert.Equal(t, before+total, balanceOf(poster))
	uassert.Equal(t, "refunded", mustSlots(id).Slot(0).Status.String())
	uassert.Equal(t, int64(0), escrowTotal)
	uassert.Equal(t, 0, active.Size())
	assertInvariant(t)
}

func TestSlots_CancelRefund(cur realm, t *testing.T) {
	defer resetTestState()
	testing.SetHeight(baseH)
	total := int64(9000000)
	testing.IssueCoins(realmAddr(), ugnot(total))
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(ugnot(total))
	id := PostSlots(cross(cur), "q", "", 3, lease, review, deadline)

	testing.SetRealm(testing.NewUserRealm(w1))
	Claim(cross(cur), id)
	Submit(cross(cur), id, "https://p", "")

	// cancel: two free slots refund, submitted slot keeps working
	testing.SetRealm(testing.NewUserRealm(poster))
	before := balanceOf(poster)
	Cancel(cross(cur), id)
	uassert.Equal(t, before+6000000, balanceOf(poster))
	uassert.Equal(t, int64(3000000), escrowTotal)
	uassert.Equal(t, 1, active.Size())
	assertInvariant(t)

	// submitted slot still settles by auto-accept
	testing.SetHeight(baseH + review + 1)
	testing.SetRealm(testing.NewUserRealm(w1))
	ClaimPayout(cross(cur), id)
	uassert.Equal(t, int64(3000000), balanceOf(w1))
	uassert.Equal(t, int64(0), escrowTotal)
	uassert.Equal(t, 0, active.Size())
	assertInvariant(t)
}

// ── Contest flow ────────────────────────────────────────────────────────

func TestContest_AwardPayout(cur realm, t *testing.T) {
	defer resetTestState()
	testing.SetHeight(baseH)
	reward := int64(5000000)
	testing.IssueCoins(realmAddr(), ugnot(reward))
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(ugnot(reward))
	id := PostContest(cross(cur), "logo design", "spec", 3, review, deadline)
	assertInvariant(t)

	for i, w := range []address{w1, w2} {
		_ = i
		testing.SetRealm(testing.NewUserRealm(w))
		Submit(cross(cur), id, "https://entry/"+w.String(), "note")
	}
	q := mustContest(id)
	uassert.Equal(t, 2, q.EntryCount())

	// poster disqualifies one, awards the other at the deadline
	testing.SetHeight(deadline)
	testing.SetRealm(testing.NewUserRealm(poster))
	Disqualify(cross(cur), id, 0, "off brief")
	uassert.True(t, q.Entry(0).Disqualified)
	Award(cross(cur), id, 1)
	uassert.Equal(t, reward, balanceOf(w2))
	uassert.Equal(t, int64(0), escrowTotal)
	uassert.Equal(t, 0, active.Size())
	assertInvariant(t)

	wp := findProfile(w2)
	uassert.Equal(t, 1, wp.Paid)
	uassert.Equal(t, reward, wp.Earned)
	pp := findProfile(poster)
	uassert.Equal(t, reward, pp.Spent)
}

func TestContest_SplitPayoutExact(cur realm, t *testing.T) {
	defer resetTestState()
	testing.SetHeight(baseH)
	reward := int64(10000000)
	testing.IssueCoins(realmAddr(), ugnot(reward))
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(ugnot(reward))
	id := PostContest(cross(cur), "meme contest", "", 4, review, deadline)

	for _, w := range []address{w1, w2, w3} {
		testing.SetRealm(testing.NewUserRealm(w))
		Submit(cross(cur), id, "https://e/"+w.String(), "")
	}
	testing.SetRealm(testing.NewUserRealm(poster))
	Disqualify(cross(cur), id, 2, "stolen")

	// judging lapses; a third party triggers the split
	testing.SetHeight(deadline + review + 1)
	testing.SetRealm(testing.NewUserRealm(rando))
	ClaimPayout(cross(cur), id)

	uassert.Equal(t, int64(5000000), balanceOf(w1))
	uassert.Equal(t, int64(5000000), balanceOf(w2))
	uassert.Equal(t, int64(0), balanceOf(w3))
	uassert.Equal(t, int64(0), escrowTotal)
	uassert.Equal(t, 0, active.Size())
	assertInvariant(t)

	wp := findProfile(w1)
	uassert.Equal(t, 1, wp.Splits)
	uassert.Equal(t, int64(10000000), paidTotal)
}

func TestContest_SplitRemainder(cur realm, t *testing.T) {
	defer resetTestState()
	testing.SetHeight(baseH)
	reward := int64(100001) // 100001 / 3 = 33333 each, remainder 2 to poster
	testing.IssueCoins(realmAddr(), ugnot(reward))
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(ugnot(reward))
	id := PostContest(cross(cur), "tiny", "", 4, review, deadline)
	for _, w := range []address{w1, w2, w3} {
		testing.SetRealm(testing.NewUserRealm(w))
		Submit(cross(cur), id, "https://e", "")
	}
	before := balanceOf(poster)
	testing.SetHeight(deadline + review + 1)
	testing.SetRealm(testing.NewUserRealm(rando))
	ClaimPayout(cross(cur), id)
	uassert.Equal(t, int64(33333), balanceOf(w1))
	uassert.Equal(t, int64(33333), balanceOf(w2))
	uassert.Equal(t, int64(33333), balanceOf(w3))
	uassert.Equal(t, before+2, balanceOf(poster))
	uassert.Equal(t, int64(99999), paidTotal)
	assertInvariant(t)
}

func TestContest_RefundAndCancel(cur realm, t *testing.T) {
	defer resetTestState()
	testing.SetHeight(baseH)
	reward := int64(5000000)
	testing.SetRealm(testing.NewUserRealm(poster))

	// cancel: only with zero entries
	testing.IssueCoins(realmAddr(), ugnot(reward))
	testing.SetOriginSend(ugnot(reward))
	id1 := PostContest(cross(cur), "a", "", 3, review, deadline)
	before := balanceOf(poster)
	Cancel(cross(cur), id1)
	uassert.Equal(t, before+reward, balanceOf(poster))
	assertInvariant(t)

	// refund: all entries disqualified, past deadline
	testing.IssueCoins(realmAddr(), ugnot(reward))
	testing.SetOriginSend(ugnot(reward))
	id2 := PostContest(cross(cur), "b", "", 3, review, deadline)
	testing.SetRealm(testing.NewUserRealm(w1))
	Submit(cross(cur), id2, "https://e", "")
	testing.SetRealm(testing.NewUserRealm(poster))
	Disqualify(cross(cur), id2, 0, "bad")
	testing.SetHeight(deadline)
	before = balanceOf(poster)
	Refund(cross(cur), id2)
	uassert.Equal(t, before+reward, balanceOf(poster))
	assertInvariant(t)
}

// ── JSON read API ───────────────────────────────────────────────────────

func TestTotalsJSON(cur realm, t *testing.T) {
	defer resetTestState()
	testing.SetHeight(baseH)
	total := int64(9000000)
	testing.IssueCoins(realmAddr(), ugnot(total))
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(ugnot(total))
	PostSlots(cross(cur), "q", "", 3, lease, review, deadline)

	s := TotalsJSON()
	uassert.True(t, strings.Contains(s, `"size":1`))
	uassert.True(t, strings.Contains(s, `"escrow":"9000000"`))
	uassert.True(t, strings.Contains(s, `"paid":"0"`))
	uassert.True(t, strings.Contains(s, `"height":"1000"`))
}

func TestQuestJSON(cur realm, t *testing.T) {
	defer resetTestState()
	testing.SetHeight(baseH)
	total := int64(9000000)
	testing.IssueCoins(realmAddr(), ugnot(total))
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(ugnot(total))
	id := PostSlots(cross(cur), "caf\u00e9 \u2014 \"quoted\" \\ tab\tend", "spec", 3, lease, review, deadline)

	uassert.Equal(t, "null", QuestJSON(999))

	s := QuestJSON(id)
	uassert.True(t, strings.Contains(s, `"id":1`))
	uassert.True(t, strings.Contains(s, `"kind":"slots"`))
	uassert.True(t, strings.Contains(s, `"phase":"open"`))
	uassert.True(t, strings.Contains(s, `"share":"3000000"`))
	uassert.True(t, strings.Contains(s, `"slot_count":3`))
	// UTF-8 preserved raw; quote/backslash escaped; control char \u escaped
	uassert.True(t, strings.Contains(s, "caf\u00e9 \u2014"))
	uassert.True(t, strings.Contains(s, `\"quoted\"`))
	uassert.True(t, strings.Contains(s, `\\`))
	uassert.True(t, strings.Contains(s, `\u0009`))
	uassert.True(t, strings.Contains(s, `"slots":[`))
	uassert.True(t, strings.Contains(s, `"history":[`))
}

func TestQuestsJSON_Clamp(cur realm, t *testing.T) {
	defer resetTestState()
	testing.SetHeight(baseH)
	total := int64(1000000)
	for i := 0; i < 3; i++ {
		testing.IssueCoins(realmAddr(), ugnot(total))
		testing.SetRealm(testing.NewUserRealm(poster))
		testing.SetOriginSend(ugnot(total))
		PostSlots(cross(cur), "q"+strconv.Itoa(i), "", 1, lease, review, deadline)
	}
	s := QuestsJSON(0, 100)
	uassert.True(t, strings.HasPrefix(s, `[{"id":1`))
	uassert.True(t, strings.Contains(s, `{"id":3`))
	uassert.Equal(t, "[]", QuestsJSON(50, 60))
	s = QuestsJSON(2, 3)
	uassert.True(t, strings.HasPrefix(s, `[{"id":2`))
	uassert.False(t, strings.Contains(s, `"id":1,`))
}

func TestActiveJSON(cur realm, t *testing.T) {
	defer resetTestState()
	testing.SetHeight(baseH)
	total := int64(1000000)
	testing.IssueCoins(realmAddr(), ugnot(total*2))
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(ugnot(total))
	id1 := PostSlots(cross(cur), "a", "", 1, lease, review, deadline)
	testing.SetOriginSend(ugnot(total))
	PostSlots(cross(cur), "b", "", 1, lease, review, deadline)
	uassert.Equal(t, "[1,2]", ActiveJSON())

	// settle quest 1 fully -> it leaves the active index
	testing.SetRealm(testing.NewUserRealm(w1))
	Claim(cross(cur), id1)
	Submit(cross(cur), id1, "https://p", "")
	testing.SetRealm(testing.NewUserRealm(poster))
	Accept(cross(cur), id1, 0)
	uassert.Equal(t, "[2]", ActiveJSON())
}

func TestProfileJSON(cur realm, t *testing.T) {
	defer resetTestState()
	testing.SetHeight(baseH)
	total := int64(1000000)
	testing.IssueCoins(realmAddr(), ugnot(total))
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(ugnot(total))
	id := PostSlots(cross(cur), "a", "", 1, lease, review, deadline)
	testing.SetRealm(testing.NewUserRealm(w1))
	Claim(cross(cur), id)
	Submit(cross(cur), id, "https://p", "")
	testing.SetRealm(testing.NewUserRealm(poster))
	Accept(cross(cur), id, 0)

	s := ProfileJSON(poster.String())
	uassert.True(t, strings.Contains(s, `"posted":1`))
	uassert.True(t, strings.Contains(s, `"spent":"1000000"`))
	s = ProfileJSON(w1.String())
	uassert.True(t, strings.Contains(s, `"paid":1`))
	uassert.True(t, strings.Contains(s, `"earned":"1000000"`))
	uassert.True(t, strings.Contains(s, `"accepted":1`))
	// zero profile for a stranger; null for garbage
	s = ProfileJSON(rando.String())
	uassert.True(t, strings.Contains(s, `"posted":0`))
	uassert.Equal(t, "null", ProfileJSON("not-an-address"))
}

// ── Render smoke ────────────────────────────────────────────────────────

func TestRender_Smoke(cur realm, t *testing.T) {
	defer resetTestState()
	testing.SetHeight(baseH)
	total := int64(9000000)
	testing.IssueCoins(realmAddr(), ugnot(total+5000000))
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(ugnot(total))
	id1 := PostSlots(cross(cur), "Board & <html> quest", "spec <b>bold</b>", 3, lease, review, deadline)
	testing.SetOriginSend(ugnot(5000000))
	id2 := PostContest(cross(cur), "Contest q", "", 3, review, deadline)

	testing.SetRealm(testing.NewUserRealm(w1))
	Claim(cross(cur), id1)
	Submit(cross(cur), id1, "https://p", "note")
	Submit(cross(cur), id2, "https://e", "")

	for _, path := range []string{"", "about", "q/1", "q/2", "q/999", "u/" + poster.String(), "u/" + w1.String(), "u/" + rando.String(), "nope"} {
		out := Render(path)
		uassert.False(t, out == "", "empty render for "+path)
	}

	board := Render("")
	uassert.True(t, strings.Contains(board, "# Guildhall"))
	uassert.True(t, strings.Contains(board, "`contest`"))
	uassert.True(t, strings.Contains(board, "9 GNOT"))

	qp := Render("q/1")
	uassert.True(t, strings.Contains(qp, "## Slots"))
	uassert.True(t, strings.Contains(qp, "## Commands"))
	uassert.True(t, strings.Contains(qp, "-func Accept"))
	uassert.True(t, strings.Contains(qp, "Post work, lock GNOT") == false) // no v1 slogan leak
	// user HTML escaped in title/spec render
	uassert.False(t, strings.Contains(qp, "<b>bold</b>"))

	cp := Render("q/2")
	uassert.True(t, strings.Contains(cp, "`contest`"))
	uassert.True(t, strings.Contains(cp, "## Entries"))
	uassert.True(t, strings.Contains(cp, "-func Submit"))
}

func TestRender_UnsettledContest(cur realm, t *testing.T) {
	defer resetTestState()
	testing.SetHeight(baseH)
	testing.IssueCoins(realmAddr(), ugnot(10000000))
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(ugnot(5000000))
	PostContest(cross(cur), "empty contest", "", 3, review, deadline)
	testing.SetOriginSend(ugnot(5000000))
	idFull := PostContest(cross(cur), "full contest", "", 3, review, deadline)
	testing.SetRealm(testing.NewUserRealm(w1))
	Submit(cross(cur), idFull, "https://e", "")

	// Judging lapsed on both: only the contest with entries awaits a split.
	testing.SetHeight(deadline + review + 1)
	board := Render("")
	uassert.True(t, strings.Contains(board, "no valid entries, refundable to the poster"))
	uassert.True(t, strings.Contains(board, "awaiting the split"))
	uassert.False(t, strings.Contains(board, "0 entries"))
}

// TestAward_PaidTotal guards the regression where Award counted the reward
// in paidTotal twice (once inline, once via recordPayout).
func TestAward_PaidTotal(cur realm, t *testing.T) {
	defer resetTestState()
	testing.SetHeight(baseH)
	reward := int64(5000000)
	testing.IssueCoins(realmAddr(), ugnot(reward))
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(ugnot(reward))
	id := PostContest(cross(cur), "c", "", 3, review, deadline)
	testing.SetRealm(testing.NewUserRealm(w1))
	Submit(cross(cur), id, "https://e", "")
	testing.SetHeight(deadline)
	testing.SetRealm(testing.NewUserRealm(poster))
	Award(cross(cur), id, 0)

	uassert.Equal(t, reward, paidTotal)
	s := TotalsJSON()
	uassert.True(t, strings.Contains(s, `"paid":"5000000"`),
		"TotalsJSON paid must equal the reward exactly once: "+s)
	assertInvariant(t)
}

// TestLedgerInvariant walks a mixed sequence over both quest kinds and
// checks after every step that every escrowed ugnot is accounted for:
//
//	posted == paidTotal + refundedToPosters + escrowTotal
//	realm ugnot balance == escrowTotal
func TestLedgerInvariant(cur realm, t *testing.T) {
	defer resetTestState()
	var posted, refunded int64
	ledger := func(label string) {
		t.Helper()
		if posted != paidTotal+refunded+escrowTotal {
			t.Fatalf("%s: posted %d != paid %d + refunded %d + escrow %d",
				label, posted, paidTotal, refunded, escrowTotal)
		}
		assertInvariant(t)
	}
	post := func(total int64) uint64 { // must be called in the test's frame
		return 0
	}
	_ = post

	testing.SetHeight(baseH)

	// Post every quest at baseH so its deadline check passes; heights move
	// afterwards. q1 slots 9M/3, q2 contest 5M, q3 contest 100001, q4 contest
	// 6M (never entered), q5 slots 3M/1, q6 slots 3M/1.
	type postSpec struct {
		kind  string
		total int64
	}
	_ = postSpec{}

	testing.IssueCoins(realmAddr(), ugnot(9000000))
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(ugnot(9000000))
	id1 := PostSlots(cross(cur), "s1", "", 3, lease, review, deadline)
	posted += 9000000
	testing.IssueCoins(realmAddr(), ugnot(5000000))
	testing.SetOriginSend(ugnot(5000000))
	id2 := PostContest(cross(cur), "c1", "", 3, review, deadline)
	posted += 5000000
	testing.IssueCoins(realmAddr(), ugnot(100001))
	testing.SetOriginSend(ugnot(100001))
	id3 := PostContest(cross(cur), "c2", "", 3, review, deadline)
	posted += 100001
	testing.IssueCoins(realmAddr(), ugnot(6000000))
	testing.SetOriginSend(ugnot(6000000))
	id4 := PostContest(cross(cur), "c3", "", 3, review, deadline)
	posted += 6000000
	testing.IssueCoins(realmAddr(), ugnot(3000000))
	testing.SetOriginSend(ugnot(3000000))
	id5 := PostSlots(cross(cur), "s2", "", 1, lease, review, deadline)
	posted += 3000000
	testing.IssueCoins(realmAddr(), ugnot(3000000))
	testing.SetOriginSend(ugnot(3000000))
	id6 := PostSlots(cross(cur), "s3", "", 1, lease, review, deadline)
	posted += 3000000
	ledger("post all")

	// q1: two workers submit; accept slot 0, reject slot 1 (reopens), then
	// cancel -> both free slots' shares back to the poster.
	testing.SetRealm(testing.NewUserRealm(w1))
	Claim(cross(cur), id1)
	Submit(cross(cur), id1, "https://p", "")
	testing.SetRealm(testing.NewUserRealm(w2))
	Claim(cross(cur), id1)
	Submit(cross(cur), id1, "https://p", "")
	testing.SetRealm(testing.NewUserRealm(poster))
	Accept(cross(cur), id1, 0)
	ledger("q1 accept")
	Reject(cross(cur), id1, 1, "no")
	ledger("q1 reject reopen")
	Cancel(cross(cur), id1)
	refunded += 6000000
	ledger("q1 cancel")

	// q2 + q3 entries while open.
	for _, w := range []address{w1, w2, w3} {
		testing.SetRealm(testing.NewUserRealm(w))
		Submit(cross(cur), id2, "https://e", "")
		Submit(cross(cur), id3, "https://e", "")
	}
	ledger("contest entries")

	// q5: claim + submit for the auto-payout path.
	testing.SetRealm(testing.NewUserRealm(w1))
	Claim(cross(cur), id5)
	Submit(cross(cur), id5, "https://p", "")

	// q6: claim + submit near the deadline so its review window overlaps it.
	testing.SetHeight(deadline - lease - 10)
	testing.SetRealm(testing.NewUserRealm(w1))
	Claim(cross(cur), id6)
	Submit(cross(cur), id6, "https://p", "")

	// Judging window: q2 award; q4 refund (no entries).
	testing.SetHeight(deadline)
	testing.SetRealm(testing.NewUserRealm(poster))
	Disqualify(cross(cur), id2, 2, "bad")
	Award(cross(cur), id2, 0)
	ledger("q2 award")
	Refund(cross(cur), id4)
	refunded += 6000000
	ledger("q4 refund")

	// q6: reject inside review but past the deadline -> share to poster.
	testing.SetHeight(deadline - lease - 10 + review - 50)
	testing.SetRealm(testing.NewUserRealm(poster))
	Reject(cross(cur), id6, 0, "no")
	refunded += 3000000
	ledger("q6 reject refund")

	// Past judging: q3 split (100001 / 3 = 33333 each, remainder 2 to
	// poster), q5 auto payout.
	testing.SetHeight(deadline + review + 1)
	testing.SetRealm(testing.NewUserRealm(rando))
	ClaimPayout(cross(cur), id3)
	refunded += 2
	ledger("q3 split")
	testing.SetRealm(testing.NewUserRealm(w1))
	ClaimPayout(cross(cur), id5)
	ledger("q5 auto payout")

	uassert.Equal(t, int64(0), escrowTotal)
	uassert.Equal(t, 0, active.Size())
}

// ── Minimum reward + board caps ─────────────────────────────────────────

func TestPostSlots_MinShare(cur realm, t *testing.T) {
	defer resetTestState()
	testing.SetHeight(baseH)
	testing.SetRealm(testing.NewUserRealm(poster))
	// 200000 / 3 slots = 66666 ugnot each, under the 0.1 GNOT minimum.
	testing.IssueCoins(realmAddr(), ugnot(200000))
	testing.SetOriginSend(ugnot(200000))
	uassert.AbortsContains(t, cur, "each slot must pay at least 0.1 GNOT", func() {
		PostSlots(cross(cur), "t", "", 3, lease, review, deadline)
	})
	// Exactly 0.1 GNOT per slot posts fine.
	testing.IssueCoins(realmAddr(), ugnot(300000))
	testing.SetOriginSend(ugnot(300000))
	id := PostSlots(cross(cur), "t", "", 3, lease, review, deadline)
	uassert.Equal(t, uint64(1), id)
	uassert.Equal(t, int64(300000), escrowTotal)
}

func TestPostContest_MinReward(cur realm, t *testing.T) {
	defer resetTestState()
	testing.SetHeight(baseH)
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.IssueCoins(realmAddr(), ugnot(99999))
	testing.SetOriginSend(ugnot(99999))
	uassert.AbortsContains(t, cur, "contest reward must be at least 0.1 GNOT", func() {
		PostContest(cross(cur), "t", "", 3, review, deadline)
	})
	// Exactly 0.1 GNOT posts fine.
	testing.IssueCoins(realmAddr(), ugnot(100000))
	testing.SetOriginSend(ugnot(100000))
	id := PostContest(cross(cur), "t", "", 3, review, deadline)
	uassert.Equal(t, uint64(1), id)
	uassert.Equal(t, int64(100000), escrowTotal)
}

func TestRender_BoardOpenCap(cur realm, t *testing.T) {
	defer resetTestState()
	testing.SetHeight(baseH)
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.IssueCoins(realmAddr(), ugnot(150000*55))
	for i := 0; i < maxBoardRows+5; i++ {
		testing.SetOriginSend(ugnot(150000))
		PostSlots(cross(cur), "q"+strconv.Itoa(i), "", 1, lease, review, deadline)
	}
	board := Render("")
	uassert.True(t, strings.Contains(board, "**Board:** 55 open quests"))
	uassert.Equal(t, maxBoardRows, strings.Count(board, ":q/"))
	uassert.True(t, strings.Contains(board,
		"…and 5 more open quests on [the site](https://guildhall.heclab.xyz/quests)"))
}

func TestRender_BoardLiveCap(cur realm, t *testing.T) {
	defer resetTestState()
	testing.SetHeight(baseH)
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.IssueCoins(realmAddr(), ugnot(150000*51))
	var ids []uint64
	for i := 0; i < maxBoardRows+1; i++ {
		testing.SetOriginSend(ugnot(150000))
		ids = append(ids, PostSlots(cross(cur), "q"+strconv.Itoa(i), "", 1, lease, review, deadline))
	}
	// One slot each; claiming all moves every quest to in progress.
	testing.SetRealm(testing.NewUserRealm(w1))
	for _, id := range ids {
		Claim(cross(cur), id)
	}
	board := Render("")
	uassert.True(t, strings.Contains(board, "0 open quests"))
	uassert.Equal(t, maxBoardRows, strings.Count(board, ":q/"))
	uassert.True(t, strings.Contains(board,
		"…and 1 more in progress on [the site](https://guildhall.heclab.xyz/quests)"))
}

func TestRender_BoardTopByReward(cur realm, t *testing.T) {
	defer resetTestState()
	testing.SetHeight(baseH)
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.IssueCoins(realmAddr(), ugnot(1000000*60))
	// 55 quests at 0.15 GNOT, then two big ones posted last: they must
	// still lead the capped table, highest first, ties by lower id.
	for i := 0; i < maxBoardRows+5; i++ {
		testing.SetOriginSend(ugnot(150000))
		PostSlots(cross(cur), "small"+strconv.Itoa(i), "", 1, lease, review, deadline)
	}
	testing.SetOriginSend(ugnot(3000000))
	PostSlots(cross(cur), "bigthree", "", 1, lease, review, deadline)
	testing.SetOriginSend(ugnot(5000000))
	PostSlots(cross(cur), "bigfive", "", 1, lease, review, deadline)
	board := Render("")
	five, three, first := strings.Index(board, "bigfive"), strings.Index(board, "bigthree"), strings.Index(board, "small0]")
	urequire.True(t, five >= 0 && three >= 0 && first >= 0)
	uassert.True(t, five < three && three < first)
	uassert.Equal(t, maxBoardRows, strings.Count(board, ":q/"))
	uassert.False(t, strings.Contains(board, "small48]"))
	uassert.True(t, strings.Contains(board, "small47]"))
}
