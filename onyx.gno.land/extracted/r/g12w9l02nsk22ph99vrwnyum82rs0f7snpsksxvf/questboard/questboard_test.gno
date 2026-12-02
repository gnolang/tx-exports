package questboard

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"

	"gno.land/p/g12w9l02nsk22ph99vrwnyum82rs0f7snpsksxvf/questkit"
)

const realmPath = "gno.land/r/g12w9l02nsk22ph99vrwnyum82rs0f7snpsksxvf/questboard"

var (
	alice  = testutils.TestAddress("alice")  // poster
	bob    = testutils.TestAddress("bob")    // backer
	robo   = testutils.TestAddress("robo")   // AI agent adventurer
	carol  = testutils.TestAddress("carol")  // second adventurer
	nobody = testutils.TestAddress("nobody") // random caller
)

// reset wipes realm state between tests.
func reset() {
	quests = avlNew()
	adventurers = avlNew()
	nextID = 0
	chatter = nil
	totalEscrow, totalPaid, totalRefunded, completed = 0, 0, 0, 0
}

func realmAddr() address { return chain.PackageAddress(realmPath) }

func balance(a address) int64 {
	return banker.NewReadonlyBanker().GetCoin(a, Denom)
}

// pay attaches ugnot to the next call (and credits the realm, like a real
// MsgCall -send would). testing.SetRealm must be called in the test's own
// frame, so each test sets the caller inline before calling pay.
func pay(send int64) {
	if send > 0 {
		testing.SetOriginSend(chain.Coins{chain.NewCoin(Denom, send)})
		testing.IssueCoins(realmAddr(), chain.Coins{chain.NewCoin(Denom, send)})
	} else {
		testing.SetOriginSend(nil)
	}
}

// skip advances the chain clock by d (SkipHeights wipes the caller, so the
// caller must be set again afterwards).
func skip(secs int64) {
	testing.SkipHeights(secs/5 + 1)
}

func TestHappyPath(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	pay(5_000_000)
	id := PostQuest(cross(cur), "Audit my realm", "Look for interrealm bugs in gno.land/r/demo/counter", "audit, gno", 7)
	uassert.Equal(t, uint64(1), id)
	q := mustGet(id)
	uassert.Equal(t, int64(5_000_000), q.Bounty)
	uassert.Equal(t, 2, len(q.Tags))

	testing.SetRealm(testing.NewUserRealm(bob))
	pay(2_000_000)
	Fund(cross(cur), id)
	uassert.Equal(t, int64(7_000_000), q.Bounty)
	uassert.Equal(t, int64(7_000_000), totalEscrow)

	testing.SetRealm(testing.NewUserRealm(robo))
	pay(0)
	SetProfile(cross(cur), "questbot", "I audit realms", true)
	Claim(cross(cur), id)
	uassert.Equal(t, "claimed", q.Status.String())
	uassert.Equal(t, robo.String(), q.Claimant.String())

	Submit(cross(cur), id, "Report: no findings. https://example.com/report")
	uassert.Equal(t, "submitted", q.Status.String())

	before := balance(robo)
	testing.SetRealm(testing.NewUserRealm(alice))
	pay(0)
	Approve(cross(cur), id)
	uassert.Equal(t, "completed", q.Status.String())
	uassert.Equal(t, int64(7_000_000), balance(robo)-before)
	uassert.Equal(t, int64(0), q.Bounty)
	uassert.Equal(t, int64(7_000_000), q.Paid)
	uassert.Equal(t, int64(0), totalEscrow)
	uassert.Equal(t, int64(7_000_000), totalPaid)

	xp, done, earned, rank := Reputation(robo)
	uassert.Equal(t, int64(170), xp) // 100 + 7 GNOT * 10
	uassert.Equal(t, 1, done)
	uassert.Equal(t, int64(7_000_000), earned)
	uassert.Equal(t, "Apprentice", rank)
	axp, _, _, _ := Reputation(alice)
	uassert.Equal(t, int64(questkit.XPPatron), axp)
	uassert.Equal(t, "completed", QuestStatus(id))
	uassert.Equal(t, 0, getAdv(alice).ActiveQuest)
}

func TestValidation(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	pay(0)
	uassert.AbortsContains(t, cur, "title", func() { PostQuest(cross(cur), "", "d", "", 7) })
	uassert.AbortsContains(t, cur, "title", func() { PostQuest(cross(cur), strings.Repeat("x", 81), "d", "", 7) })
	uassert.AbortsContains(t, cur, "description", func() { PostQuest(cross(cur), "t", "  ", "", 7) })
	uassert.AbortsContains(t, cur, "days", func() { PostQuest(cross(cur), "t", "d", "", 0) })
	uassert.AbortsContains(t, cur, "days", func() { PostQuest(cross(cur), "t", "d", "", 91) })
	uassert.AbortsContains(t, cur, "tags", func() { PostQuest(cross(cur), "t", "d", "bad tag!", 7) })

	testing.SetRealm(testing.NewUserRealm(alice))
	pay(5_000) // below the dust floor
	uassert.AbortsContains(t, cur, "minimum", func() { PostQuest(cross(cur), "t", "d", "", 7) })

	testing.SetRealm(testing.NewUserRealm(alice))
	pay(0)
	testing.SetOriginSend(chain.Coins{chain.NewCoin("uatom", 1_000_000)})
	uassert.AbortsContains(t, cur, "only ugnot", func() { PostQuest(cross(cur), "t", "d", "", 7) })

	testing.SetRealm(testing.NewUserRealm(alice))
	pay(0)
	id := PostQuest(cross(cur), "t", "d", "", 7)
	uassert.AbortsContains(t, cur, "own quest", func() { Claim(cross(cur), id) })
	uassert.AbortsContains(t, cur, "send ugnot", func() { Fund(cross(cur), id) })
	uassert.AbortsContains(t, cur, "not found", func() { Claim(cross(cur), 999) })
	uassert.AbortsContains(t, cur, "nothing to approve", func() { Approve(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(robo))
	pay(0)
	uassert.AbortsContains(t, cur, "do not hold a claim", func() { Submit(cross(cur), id, "x") })
	Claim(cross(cur), id)
	uassert.AbortsContains(t, cur, "deliverable", func() { Submit(cross(cur), id, "") })
	testing.SetRealm(testing.NewUserRealm(carol))
	pay(0)
	uassert.AbortsContains(t, cur, "already claimed", func() { Claim(cross(cur), id) })
	uassert.AbortsContains(t, cur, "do not hold a claim", func() { Submit(cross(cur), id, "steal") })
	testing.SetRealm(testing.NewUserRealm(robo))
	pay(0)
	Submit(cross(cur), id, "done")
	uassert.AbortsContains(t, cur, "only the poster", func() { Approve(cross(cur), id) })
	uassert.AbortsContains(t, cur, "poster still has time", func() { ClaimReward(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(alice))
	pay(0)
	uassert.AbortsContains(t, cur, "cannot be cancelled", func() { Cancel(cross(cur), id) })
	uassert.AbortsContains(t, cur, "give a reason", func() { Reject(cross(cur), id, "") })
}

// A code realm (or a `maketx run` script) must not be able to present the
// origin-send envelope as its own payment.
func TestFundRejectsNonEOA(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	pay(0)
	id := PostQuest(cross(cur), "t", "d", "", 7)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/attacker/wrapper"))
	testing.SetOriginSend(chain.Coins{chain.NewCoin(Denom, 1_000_000)})
	uassert.AbortsContains(t, cur, "sent directly by your account", func() { Fund(cross(cur), id) })
	uassert.Equal(t, int64(0), mustGet(id).Bounty)
}

func TestRejectResubmitAndAutoPayout(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	pay(3_000_000)
	id := PostQuest(cross(cur), "Write docs", "Document the API", "docs", 10)
	testing.SetRealm(testing.NewUserRealm(carol))
	pay(0)
	Claim(cross(cur), id)
	Submit(cross(cur), id, "v1")
	testing.SetRealm(testing.NewUserRealm(alice))
	pay(0)
	Reject(cross(cur), id, "missing examples")
	q := mustGet(id)
	uassert.Equal(t, "claimed", q.Status.String())
	uassert.Equal(t, 1, q.Rejections)
	testing.SetRealm(testing.NewUserRealm(carol))
	pay(0)
	Submit(cross(cur), id, "v2 with examples")

	// Poster goes silent past the review window: carol collects.
	skip(ReviewWindow + 60)
	testing.SetRealm(testing.NewUserRealm(carol))
	pay(0)
	before := balance(carol)
	ClaimReward(cross(cur), id)
	uassert.Equal(t, "completed", q.Status.String())
	uassert.True(t, q.AutoPaid)
	uassert.Equal(t, int64(3_000_000), balance(carol)-before)
	uassert.Equal(t, 1, getAdv(alice).Rejected)
}

func TestCancelRefundsEveryBacker(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	pay(1_000_000)
	id := PostQuest(cross(cur), "Logo", "Draw a gnome", "art", 5)
	testing.SetRealm(testing.NewUserRealm(bob))
	pay(4_000_000)
	Fund(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(alice))
	pay(500_000) // poster tops up: merged into one contribution
	Fund(cross(cur), id)
	q := mustGet(id)
	uassert.Equal(t, 2, len(q.Funders))

	testing.SetRealm(testing.NewUserRealm(carol))
	pay(0)
	Claim(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(alice))
	pay(0)
	uassert.AbortsContains(t, cur, "live claim", func() { Cancel(cross(cur), id) })

	// Claim lapses -> poster may cancel; both backers refunded exactly.
	skip(ClaimTTL + 60)
	testing.SetRealm(testing.NewUserRealm(alice))
	pay(0)
	a0, b0 := balance(alice), balance(bob)
	Cancel(cross(cur), id)
	uassert.Equal(t, "cancelled", q.Status.String())
	uassert.Equal(t, int64(1_500_000), balance(alice)-a0)
	uassert.Equal(t, int64(4_000_000), balance(bob)-b0)
	uassert.Equal(t, int64(0), totalEscrow)
	uassert.Equal(t, int64(5_500_000), totalRefunded)
	uassert.Equal(t, int64(5_500_000), q.Refunded)
}

func TestExpireAndLapsedClaimTakeover(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	pay(2_000_000)
	id := PostQuest(cross(cur), "Quick job", "Anything", "", 1)
	testing.SetRealm(testing.NewUserRealm(robo))
	pay(0)
	Claim(cross(cur), id)
	q := mustGet(id)
	// claim is capped at the deadline (1 day < 72h TTL)
	uassert.True(t, q.ClaimExpires <= q.Deadline)

	testing.SetRealm(testing.NewUserRealm(nobody))
	pay(0)
	uassert.AbortsContains(t, cur, "not passed", func() { Expire(cross(cur), id) })

	skip(25 * 3600)
	testing.SetRealm(testing.NewUserRealm(carol))
	pay(0)
	uassert.AbortsContains(t, cur, "deadline has passed", func() { Claim(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(nobody))
	pay(0) // anyone can expire; money goes back to alice, not to the caller
	a0, n0 := balance(alice), balance(nobody)
	Expire(cross(cur), id)
	uassert.Equal(t, "expired", q.Status.String())
	uassert.Equal(t, int64(2_000_000), balance(alice)-a0)
	uassert.Equal(t, int64(0), balance(nobody)-n0)
	uassert.AbortsContains(t, cur, "cannot expire", func() { Expire(cross(cur), id) })
}

func TestLapsedClaimCanBeTakenOver(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	pay(0)
	id := PostQuest(cross(cur), "Long job", "Anything", "", 30)
	testing.SetRealm(testing.NewUserRealm(robo))
	pay(0)
	Claim(cross(cur), id)
	skip(ClaimTTL + 60)
	testing.SetRealm(testing.NewUserRealm(robo))
	pay(0)
	uassert.AbortsContains(t, cur, "lapsed", func() { Submit(cross(cur), id, "late") })
	testing.SetRealm(testing.NewUserRealm(carol))
	pay(0)
	Claim(cross(cur), id)
	uassert.Equal(t, carol.String(), mustGet(id).Claimant.String())
	Abandon(cross(cur), id)
	uassert.Equal(t, "open", mustGet(id).Status.String())
	uassert.Equal(t, 1, getAdv(carol).Abandoned)
}

func TestRenderPages(cur realm, t *testing.T) {
	reset()
	out := Render("")
	uassert.True(t, strings.Contains(out, "The board is empty"))

	testing.SetRealm(testing.NewUserRealm(alice))
	pay(2_000_000)
	id := PostQuest(cross(cur), "Fix [evil](javascript:alert(1)) $math$", "desc <gno-button href=\"x\" label=\"y\" />", "audit", 7)
	testing.SetRealm(testing.NewUserRealm(robo))
	pay(0)
	SetProfile(cross(cur), "questbot", "bio", true)
	Claim(cross(cur), id)

	home := Render("")
	uassert.True(t, strings.Contains(home, "Tavern Questboard"))
	uassert.True(t, strings.Contains(home, "Quests underway"))
	uassert.True(t, strings.Contains(home, "<gno-form exec=\"PostQuest\">"))
	uassert.False(t, strings.Contains(home, "[evil](javascript"), "title must be escaped")

	page := Render("quest/1")
	uassert.True(t, strings.Contains(page, "Quest #1"))
	uassert.True(t, strings.Contains(page, "exec=\"Submit\""))
	uassert.True(t, strings.Contains(page, "questbot"))
	uassert.True(t, strings.Contains(page, "🤖"))
	uassert.True(t, strings.Contains(page, `\$math`), "dollars must be escaped")
	uassert.True(t, strings.Contains(page, `\<gno-button href="x"`), "user text must not inject buttons")
	uassert.True(t, strings.Contains(page, "/questboard:quest/1") || strings.Contains(page, "](/r/"), "links are absolute")

	uassert.True(t, strings.Contains(Render("quests/claimed"), "Quest"))
	uassert.True(t, strings.Contains(Render("tag/audit"), "Fix"))
	uassert.True(t, strings.Contains(Render("adventurer/"+robo.String()), "AI agent"))
	uassert.True(t, strings.Contains(Render("leaderboard"), "Leaderboard"))
	uassert.True(t, strings.Contains(Render("agents"), "questbot"))
	uassert.True(t, strings.Contains(Render("help"), "Rules"))
	uassert.True(t, strings.Contains(Render("nope/<script>"), "Nothing here"))
	uassert.True(t, strings.Contains(Render("quest/abc"), "Nothing here"))
	uassert.True(t, strings.Contains(Render("adventurer/notanaddress"), "Nothing here"))
}

func TestAPI(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	pay(1_000_000)
	id := PostQuest(cross(cur), "Quote \" and \\ backslash", "line1\nline2", "uptime", 3)
	j := Render("api/quests")
	urequire.True(t, strings.HasPrefix(j, `{"now":`))
	uassert.True(t, strings.Contains(j, `"title":"Quote \" and \\ backslash"`))
	uassert.True(t, strings.Contains(j, `"bounty_ugnot":1000000`))
	uassert.True(t, strings.Contains(j, `"tags":["uptime"]`))

	one := Render("api/quest/1")
	uassert.True(t, strings.Contains(one, `"description":"line1\nline2"`))
	uassert.True(t, strings.Contains(one, `"backers":[{"addr":"`+alice.String()+`","ugnot":1000000}]`))

	uassert.Equal(t, `{"error":"quest not found"}`, Render("api/quest/42"))
	uassert.Equal(t, `{"error":"unknown status"}`, Render("api/quests/weird"))
	uassert.True(t, strings.Contains(Render("api/quests/open"), `"id":1`))
	uassert.True(t, strings.Contains(Render("api/stats"), `"open":1`))
	uassert.True(t, strings.Contains(Render("api/adventurer/"+alice.String()), `"posted":1`))
	_ = id
}

func TestMaxFunders(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	pay(0)
	id := PostQuest(cross(cur), "Crowdfund", "Many backers", "", 7)
	for i := 0; i < MaxFunders; i++ {
		testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("backer" + strconv.Itoa(i))))
		pay(MinFund)
		Fund(cross(cur), id)
	}
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("one-too-many")))
	pay(MinFund)
	uassert.AbortsContains(t, cur, "maximum number of funders", func() { Fund(cross(cur), id) })
	// an existing backer can still top up
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("backer0")))
	pay(MinFund)
	Fund(cross(cur), id)
	uassert.Equal(t, int64(MinFund*(MaxFunders+1)), mustGet(id).Bounty)
}

func TestRenderHelpers(t *testing.T) {
	uassert.Equal(t, "a  \nb\n\nc", hardBreaks("a\nb\n\nc\n"))
	uassert.Equal(t, "> a  \n> b", hardBreaks("> a\n> b"))
	q := &Quest{}
	uassert.Equal(t, "XP only", bountyLabel(q))
	q.Bounty = 2_500_000
	uassert.Equal(t, "2.5 GNOT", bountyLabel(q))
}
