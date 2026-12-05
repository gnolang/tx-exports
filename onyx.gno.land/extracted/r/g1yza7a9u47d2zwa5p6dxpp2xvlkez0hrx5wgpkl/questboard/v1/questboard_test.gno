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

var (
	pkgAddr = chain.PackageAddress("gno.land/r/g1yza7a9u47d2zwa5p6dxpp2xvlkez0hrx5wgpkl/questboard/v1")
	giver   = testutils.TestAddress("giver")
	backer  = testutils.TestAddress("backer")
	alice   = testutils.TestAddress("alice")
	bob     = testutils.TestAddress("bob")
)

const blocksPerDay = 24 * 60 * 60 / 5

func reset() {
	ids = seqid.ID(0)
	quests = avl.Tree{}
	heroes = avl.Tree{}
	inEscrow, paidOut, completed = 0, 0, 0
}

func coins(n int64) chain.Coins {
	if n == 0 {
		return nil
	}
	return chain.Coins{{Denom, n}}
}

func balance(a address) int64 {
	return banker.NewReadonlyBanker().GetCoin(a, Denom)
}


func TestPostQuest(cur realm, t *testing.T) {
	reset()
	testing.IssueCoins(pkgAddr, coins(5_000_000))
	testing.SetRealm(testing.NewUserRealm(giver))
	testing.SetOriginSend(coins(5_000_000))
	id := PostQuest(cross(cur), "Write a  Gno\ntutorial", "details for "+"Write a  Gno\ntutorial", "docs, Tutorial ,docs", 14)
	uassert.Equal(t, 1, id)
	title, g, reward, status, _ := QuestInfo(id)
	uassert.Equal(t, "Write a Gno tutorial", title) // whitespace collapsed
	uassert.Equal(t, giver, g)
	uassert.Equal(t, int64(5_000_000), reward)
	uassert.Equal(t, "open", status)
	uassert.Equal(t, int64(5_000_000), inEscrow)
	q := mustGet(id)
	uassert.Equal(t, 2, len(q.Tags)) // lowercased + deduplicated
	uassert.Equal(t, "tutorial", q.Tags[1])
}

func TestPostQuestValidation(cur realm, t *testing.T) {
	reset()
	testing.IssueCoins(pkgAddr, coins(999_999))
	testing.SetRealm(testing.NewUserRealm(giver))
	testing.SetOriginSend(coins(999_999))
	uassert.AbortsWithMessage(t, cur, "send at least 1 GNOT with this call", func() { PostQuest(cross(cur), "t", "", "", 7) })
	testing.SetRealm(testing.NewUserRealm(giver))
	testing.SetOriginSend(coins(0))
	uassert.AbortsWithMessage(t, cur, "send at least 1 GNOT with this call", func() { PostQuest(cross(cur), "t", "", "", 7) })
	testing.IssueCoins(pkgAddr, coins(MinReward))
	testing.SetRealm(testing.NewUserRealm(giver))
	testing.SetOriginSend(coins(MinReward))
	uassert.AbortsWithMessage(t, cur, "a quest needs a title", func() { PostQuest(cross(cur), "   ", "", "", 7) })
	uassert.AbortsWithMessage(t, cur, "days must be between 1 and 90", func() { PostQuest(cross(cur), "t", "", "", 0) })
	uassert.AbortsWithMessage(t, cur, "days must be between 1 and 90", func() { PostQuest(cross(cur), "t", "", "", 91) })
	uassert.AbortsWithMessage(t, cur, "title too long (max 80 bytes)", func() { PostQuest(cross(cur), strings.Repeat("x", 81), "", "", 7) })
	uassert.AbortsWithMessage(t, cur, "tags may only contain a-z, 0-9 and '-'", func() { PostQuest(cross(cur), "t", "", "bad tag!", 7) })
	uassert.AbortsWithMessage(t, cur, "at most 4 tags", func() { PostQuest(cross(cur), "t", "", "a,b,c,d,e", 7) })

	testing.SetRealm(testing.NewUserRealm(giver))
	testing.SetOriginSend(chain.Coins{{"foo", 5_000_000}})
	uassert.AbortsWithMessage(t, cur, "only ugnot is accepted", func() { PostQuest(cross(cur), "t", "", "", 7) })

	// coins must come from a direct user call, not from another realm
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/someone/proxy"))
	testing.SetOriginSend(chain.Coins{{Denom, 5_000_000}})
	uassert.AbortsWithMessage(t, cur, "rewards must be sent with a direct call (gnokey maketx call or a wallet)", func() { PostQuest(cross(cur), "t", "", "", 7) })
	uassert.Equal(t, 0, quests.Size())
}

func TestFullQuestLifecycle(cur realm, t *testing.T) {
	reset()
	testing.IssueCoins(pkgAddr, coins(3_000_000))
	testing.SetRealm(testing.NewUserRealm(giver))
	testing.SetOriginSend(coins(3_000_000))
	id := PostQuest(cross(cur), "Fix the tavern door", "details for "+"Fix the tavern door", "docs, Tutorial ,docs", 7)

	testing.IssueCoins(pkgAddr, coins(2_000_000))
	testing.SetRealm(testing.NewUserRealm(backer))
	testing.SetOriginSend(coins(2_000_000))
	BackQuest(cross(cur), id)
	testing.IssueCoins(pkgAddr, coins(500_000))
	testing.SetRealm(testing.NewUserRealm(backer))
	testing.SetOriginSend(coins(500_000))
	BackQuest(cross(cur), id) // merges with the previous backing
	uassert.Equal(t, 2, len(mustGet(id).Backings))
	uassert.Equal(t, int64(5_500_000), mustGet(id).Reward())

	testing.SetRealm(testing.NewUserRealm(giver))
	testing.SetOriginSend(coins(0))
	uassert.AbortsWithMessage(t, cur, "quest givers cannot answer their own quest", func() { SubmitWork(cross(cur), id, "me") })

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(coins(0))
	SubmitWork(cross(cur), id, "https://github.com/alice/door/pull/1")
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(coins(0))
	SubmitWork(cross(cur), id, "first try")
	SubmitWork(cross(cur), id, "second try") // replaces
	q := mustGet(id)
	uassert.Equal(t, 2, len(q.Submissions))
	uassert.Equal(t, "second try", q.Submissions[1].Proof)

	// only the giver can award, and only to someone who submitted
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(coins(0))
	uassert.AbortsWithMessage(t, cur, "only the quest giver can award this quest", func() { Award(cross(cur), id, bob) })
	testing.SetRealm(testing.NewUserRealm(giver))
	testing.SetOriginSend(coins(0))
	uassert.AbortsWithMessage(t, cur, "that adventurer has not submitted work for this quest", func() { Award(cross(cur), id, backer) })
	// cannot withdraw before the deadline once work is submitted
	uassert.AbortsWithMessage(t, cur, "work has been submitted: you can award it, or withdraw after the deadline", func() { Withdraw(cross(cur), id) })

	before := balance(alice)
	Award(cross(cur), id, alice)
	uassert.Equal(t, int64(5_500_000), balance(alice)-before)
	uassert.Equal(t, "completed", q.Status.String())
	uassert.Equal(t, alice, q.Winner)
	uassert.Equal(t, int64(0), inEscrow)
	uassert.Equal(t, int64(5_500_000), paidOut)
	uassert.Equal(t, 1, completed)

	n, rank := Renown(alice)
	uassert.Equal(t, 1, n)
	uassert.Equal(t, "Apprentice", rank)
	n, rank = Renown(bob)
	uassert.Equal(t, 0, n)
	uassert.Equal(t, "Wanderer", rank)

	// closed quests reject everything
	uassert.AbortsWithMessage(t, cur, "quest is completed", func() { Award(cross(cur), id, alice) })
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(coins(0))
	uassert.AbortsWithMessage(t, cur, "quest is completed", func() { SubmitWork(cross(cur), id, "late") })
	uassert.AbortsWithMessage(t, cur, "quest not found", func() { SubmitWork(cross(cur), 42, "x") })
}

func TestWithdrawRules(cur realm, t *testing.T) {
	reset()
	// no submissions: giver may withdraw any time, backers refunded
	testing.IssueCoins(pkgAddr, coins(1_000_000))
	testing.SetRealm(testing.NewUserRealm(giver))
	testing.SetOriginSend(coins(1_000_000))
	id := PostQuest(cross(cur), "Map the cellar", "details for "+"Map the cellar", "docs, Tutorial ,docs", 3)
	testing.IssueCoins(pkgAddr, coins(400_000))
	testing.SetRealm(testing.NewUserRealm(backer))
	testing.SetOriginSend(coins(400_000))
	BackQuest(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(coins(0))
	uassert.AbortsWithMessage(t, cur, "only the quest giver can withdraw this quest", func() { Withdraw(cross(cur), id) })
	gb, bb := balance(giver), balance(backer)
	testing.SetRealm(testing.NewUserRealm(giver))
	testing.SetOriginSend(coins(0))
	Withdraw(cross(cur), id)
	uassert.Equal(t, int64(1_000_000), balance(giver)-gb)
	uassert.Equal(t, int64(400_000), balance(backer)-bb)
	uassert.Equal(t, "withdrawn", mustGet(id).Status.String())
	uassert.Equal(t, int64(0), inEscrow)

	// with submissions: only after the deadline
	testing.IssueCoins(pkgAddr, coins(2_000_000))
	testing.SetRealm(testing.NewUserRealm(giver))
	testing.SetOriginSend(coins(2_000_000))
	id2 := PostQuest(cross(cur), "Slay the rats", "details for "+"Slay the rats", "docs, Tutorial ,docs", 1)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(coins(0))
	SubmitWork(cross(cur), id2, "done")
	testing.SkipHeights(blocksPerDay + 1)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(coins(0))
	uassert.AbortsWithMessage(t, cur, "quest deadline has passed", func() { SubmitWork(cross(cur), id2, "too late") })
	testing.IssueCoins(pkgAddr, coins(MinBacking))
	testing.SetRealm(testing.NewUserRealm(backer))
	testing.SetOriginSend(coins(MinBacking))
	uassert.AbortsWithMessage(t, cur, "quest deadline has passed", func() { BackQuest(cross(cur), id2) })
	testing.SetRealm(testing.NewUserRealm(giver))
	testing.SetOriginSend(coins(0))
	Withdraw(cross(cur), id2)
	uassert.Equal(t, "withdrawn", mustGet(id2).Status.String())
}

func TestAwardAfterDeadline(cur realm, t *testing.T) {
	reset()
	testing.IssueCoins(pkgAddr, coins(1_000_000))
	testing.SetRealm(testing.NewUserRealm(giver))
	testing.SetOriginSend(coins(1_000_000))
	id := PostQuest(cross(cur), "Brew a new ale", "details for "+"Brew a new ale", "docs, Tutorial ,docs", 1)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(coins(0))
	SubmitWork(cross(cur), id, "recipe")
	testing.SkipHeights(2 * blocksPerDay)
	testing.SetRealm(testing.NewUserRealm(giver))
	testing.SetOriginSend(coins(0))
	Award(cross(cur), id, alice) // giver can still pay late
	uassert.Equal(t, "completed", mustGet(id).Status.String())
}

func TestReclaim(cur realm, t *testing.T) {
	reset()
	testing.IssueCoins(pkgAddr, coins(2_000_000))
	testing.SetRealm(testing.NewUserRealm(giver))
	testing.SetOriginSend(coins(2_000_000))
	id := PostQuest(cross(cur), "Find the lost lute", "details for "+"Find the lost lute", "docs, Tutorial ,docs", 2)
	testing.IssueCoins(pkgAddr, coins(1_000_000))
	testing.SetRealm(testing.NewUserRealm(backer))
	testing.SetOriginSend(coins(1_000_000))
	BackQuest(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(coins(0))
	SubmitWork(cross(cur), id, "found it?")

	testing.SetRealm(testing.NewUserRealm(backer))
	testing.SetOriginSend(coins(0))
	uassert.AbortsWithMessage(t, cur, "reclaim opens 30 days after the deadline (2009-03-17T23:31:30Z)", func() { Reclaim(cross(cur), id) })
	testing.SkipHeights(32 * blocksPerDay)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(coins(0))
	uassert.AbortsWithMessage(t, cur, "only a backer of this quest can reclaim it", func() { Reclaim(cross(cur), id) })
	gb, bb := balance(giver), balance(backer)
	testing.SetRealm(testing.NewUserRealm(backer))
	testing.SetOriginSend(coins(0))
	Reclaim(cross(cur), id)
	uassert.Equal(t, int64(2_000_000), balance(giver)-gb)
	uassert.Equal(t, int64(1_000_000), balance(backer)-bb)
	uassert.Equal(t, "refunded", mustGet(id).Status.String())
}

func TestRanks(t *testing.T) {
	cases := map[int]string{0: "Wanderer", 1: "Apprentice", 2: "Apprentice", 3: "Journeyman", 5: "Veteran", 10: "Champion", 24: "Champion", 25: "Legend"}
	for n, want := range cases {
		uassert.Equal(t, want, RankFor(n))
	}
}

func TestFormatting(t *testing.T) {
	uassert.Equal(t, "1 GNOT", fmtGnot(1_000_000))
	uassert.Equal(t, "0.1 GNOT", fmtGnot(100_000))
	uassert.Equal(t, "5.25 GNOT", fmtGnot(5_250_000))
	uassert.Equal(t, `\[x\]\(javascript:alert\(1\)\) \<b\>`, esc("[x](javascript:alert(1)) <b>"))
	uassert.Equal(t, "plain note", proofText("plain note"))
	uassert.Equal(t, "[https://x.io/a](https://x.io/a)", proofText("https://x.io/a"))
	uassert.Equal(t, `https://x.io/a\(b\)`, proofText("https://x.io/a(b)"))
}

func TestRender(cur realm, t *testing.T) {
	reset()
	empty := Render("")
	uassert.True(t, strings.Contains(empty, "The board is empty"))
	uassert.True(t, strings.Contains(empty, "No quest has been completed yet"))

	testing.IssueCoins(pkgAddr, coins(4_000_000))
	testing.SetRealm(testing.NewUserRealm(giver))
	testing.SetOriginSend(coins(4_000_000))
	id := PostQuest(cross(cur), "Write docs [click](evil)", "details for "+"Write docs [click](evil)", "docs, Tutorial ,docs", 10)
	testing.IssueCoins(pkgAddr, coins(1_000_000))
	testing.SetRealm(testing.NewUserRealm(giver))
	testing.SetOriginSend(coins(1_000_000))
	id2 := PostQuest(cross(cur), "Second quest", "details for "+"Second quest", "docs, Tutorial ,docs", 10)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(coins(0))
	SubmitWork(cross(cur), id, "https://example.com/pr/7")
	testing.SetRealm(testing.NewUserRealm(giver))
	testing.SetOriginSend(coins(0))
	Award(cross(cur), id, alice)

	home := Render("")
	uassert.True(t, strings.Contains(home, "Second quest"))
	uassert.True(t, strings.Contains(home, "data:image/svg+xml;base64,")) // banner + renown chart
	uassert.True(t, strings.Contains(home, "| 1 | 1 GNOT | 1 | 4 GNOT | 2 |"))
	uassert.True(t, strings.Contains(home, "$help&func=PostQuest"))
	uassert.False(t, strings.Contains(home, "Write docs [click](evil)")) // closed quests leave the board

	qp := Render("quest/1")
	uassert.True(t, strings.Contains(qp, `Write docs \[click\]\(evil\)`))
	uassert.True(t, strings.Contains(qp, "Completed by"))
	uassert.True(t, strings.Contains(qp, "🏅"))

	open := Render("quest/2")
	uassert.True(t, strings.Contains(open, "$help&func=SubmitWork&id=2"))
	uassert.True(t, strings.Contains(open, "No adventurer has answered yet."))

	hero := Render("hero/" + alice.String())
	uassert.True(t, strings.Contains(hero, "**Rank:** Apprentice · **Quests completed:** 1 · **Earned:** 4 GNOT"))
	uassert.True(t, strings.Contains(Render("hero/"+bob.String()), "has not visited the board yet"))
	uassert.True(t, strings.Contains(Render("tag/docs"), "Second quest"))
	uassert.True(t, strings.Contains(Render("archive"), "🏅"))
	uassert.True(t, strings.Contains(Render("help"), "Escrow rules"))
	uassert.True(t, strings.Contains(Render("quest/99"), "Quest not found"))
	_ = id2
}
