package taverntrivia

import (
	"chain"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func resetTestState() {
	curator = ""
	curatorSet = false
	questions = avl.NewTree()
	schedule = avl.NewTree()
	commits = avl.NewTree()
	players = avl.NewTree()
	seasons = avl.NewTree()
	seasonPoints = avl.NewTree()
	proposals = avl.NewTree()
	nextQID = 0
	nextSeasonID = 0
	nextProposalID = 0
}

func setupCurator(cur realm, t *testing.T) address {
	t.Helper()
	c := testutils.TestAddress("curator")
	testing.SetRealm(testing.NewUserRealm(c))
	ClaimCurator(cross(cur))
	return c
}

// addDemoToday creates a demo question scheduled for today. Correct index 1.
func addDemoToday(cur realm) int {
	id := AddDemoQuestion(cross(cur), "Which language is Gno based on?",
		"Rust", "Go", "Solidity", "Python", HashAnswer(1, "curator-salt"), "Gno")
	ScheduleQuestion(cross(cur), id, today())
	return id
}

func TestHashAnswerDeterministic(cur realm, t *testing.T) {
	uassert.Equal(t, HashAnswer(1, "s"), HashAnswer(1, "s"))
	uassert.True(t, HashAnswer(1, "s") != HashAnswer(2, "s"))
	uassert.True(t, HashAnswer(1, "s") != HashAnswer(1, "other"))
	uassert.True(t, validHash(HashAnswer(0, "x")))
	uassert.False(t, validHash("xyz"))
}

func TestFullLoopDemo(cur realm, t *testing.T) {
	defer resetTestState()
	setupCurator(cur, t)
	qid := addDemoToday(cur)

	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	testing.SetRealm(testing.NewUserRealm(alice))
	CommitAnswer(cross(cur), qid, HashAnswer(1, "alice-salt"))
	testing.SetRealm(testing.NewUserRealm(bob))
	CommitAnswer(cross(cur), qid, HashAnswer(0, "bob-salt"))

	uassert.Equal(t, 2, getQuestion(qid).CommitCount)
	uassert.True(t, HasCommitted(qid, alice))

	// Demo reveal same day (commits exist).
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("curator")))
	RevealAnswer(cross(cur), qid, 1, "curator-salt")
	uassert.True(t, getQuestion(qid).Revealed)

	// Alice correct: 100 base + 20 early bonus, streak 1.
	testing.SetRealm(testing.NewUserRealm(alice))
	pts := ClaimPoints(cross(cur), qid, 1, "alice-salt")
	uassert.Equal(t, BasePoints+EarlyBonus, pts)
	uassert.Equal(t, BasePoints+EarlyBonus, PlayerPoints(alice))
	uassert.Equal(t, 1, getPlayer(alice).Streak)

	// Bob wrong: 0 points.
	testing.SetRealm(testing.NewUserRealm(bob))
	pts = ClaimPoints(cross(cur), qid, 0, "bob-salt")
	uassert.Equal(t, 0, pts)
	uassert.Equal(t, 0, PlayerPoints(bob))
	uassert.Equal(t, 0, getPlayer(bob).Streak)
}

func TestDoubleCommitRejected(cur realm, t *testing.T) {
	defer resetTestState()
	setupCurator(cur, t)
	qid := addDemoToday(cur)
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))
	CommitAnswer(cross(cur), qid, HashAnswer(1, "s1"))
	uassert.AbortsWithMessage(t, cur, "already committed for this question", func() {
		CommitAnswer(cross(cur), qid, HashAnswer(2, "s2"))
	})
}

func TestCommitWrongDayRejected(cur realm, t *testing.T) {
	defer resetTestState()
	setupCurator(cur, t)
	id := AddQuestion(cross(cur), "Q?", "a", "b", "c", "d", HashAnswer(0, "cs"), "Cat")
	ScheduleQuestion(cross(cur), id, addDays(today(), 1))
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("alice")))
	uassert.AbortsWithMessage(t, cur, "answers can only be committed on the question's day", func() {
		CommitAnswer(cross(cur), id, HashAnswer(0, "s"))
	})
}

func TestRevealRules(cur realm, t *testing.T) {
	defer resetTestState()
	c := setupCurator(cur, t)

	// Non-demo question today: reveal too early.
	id := AddQuestion(cross(cur), "Q?", "a", "b", "c", "d", HashAnswer(2, "cs"), "Cat")
	ScheduleQuestion(cross(cur), id, today())
	uassert.AbortsWithMessage(t, cur, "too early to reveal: wait until the day after the question", func() {
		RevealAnswer(cross(cur), id, 2, "cs")
	})

	// Move the question to yesterday (white-box) and try wrong salt / index.
	q := getQuestion(id)
	schedule.Remove(q.Day)
	q.Day = prevDay(today())
	schedule.Set(q.Day, id)
	uassert.AbortsWithMessage(t, cur, "reveal does not match the committed answer hash", func() {
		RevealAnswer(cross(cur), id, 2, "wrong-salt")
	})
	uassert.AbortsWithMessage(t, cur, "reveal does not match the committed answer hash", func() {
		RevealAnswer(cross(cur), id, 1, "cs")
	})
	RevealAnswer(cross(cur), id, 2, "cs")
	uassert.True(t, q.Revealed)
	uassert.AbortsWithMessage(t, cur, "answer already revealed", func() {
		RevealAnswer(cross(cur), id, 2, "cs")
	})
	_ = c
}

func TestClaimFailures(cur realm, t *testing.T) {
	defer resetTestState()
	setupCurator(cur, t)
	qid := addDemoToday(cur)
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))

	// Claim before reveal.
	uassert.AbortsWithMessage(t, cur, "answer not revealed yet", func() {
		ClaimPoints(cross(cur), qid, 1, "alice-salt")
	})
	CommitAnswer(cross(cur), qid, HashAnswer(1, "alice-salt"))

	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("curator")))
	RevealAnswer(cross(cur), qid, 1, "curator-salt")

	// No commitment for bob.
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("bob")))
	uassert.AbortsWithMessage(t, cur, "no commitment found for this question", func() {
		ClaimPoints(cross(cur), qid, 1, "bob-salt")
	})

	// Wrong salt for alice.
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "opening does not match your commitment", func() {
		ClaimPoints(cross(cur), qid, 1, "wrong-salt")
	})
	// Wrong index with the right salt also fails the hash check.
	uassert.AbortsWithMessage(t, cur, "opening does not match your commitment", func() {
		ClaimPoints(cross(cur), qid, 0, "alice-salt")
	})
	pts := ClaimPoints(cross(cur), qid, 1, "alice-salt")
	uassert.Equal(t, BasePoints+EarlyBonus, pts)
	// Double claim.
	uassert.AbortsWithMessage(t, cur, "points already claimed", func() {
		ClaimPoints(cross(cur), qid, 1, "alice-salt")
	})
}

func TestStreakBonus(cur realm, t *testing.T) {
	defer resetTestState()
	setupCurator(cur, t)
	qid := addDemoToday(cur)
	alice := testutils.TestAddress("alice")

	// White-box: alice answered correctly yesterday with a streak of 2.
	p := getOrCreatePlayer(alice)
	p.Streak = 2
	p.BestStreak = 2
	p.LastCorrectDay = prevDay(today())

	testing.SetRealm(testing.NewUserRealm(alice))
	CommitAnswer(cross(cur), qid, HashAnswer(1, "alice-salt"))
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("curator")))
	RevealAnswer(cross(cur), qid, 1, "curator-salt")
	testing.SetRealm(testing.NewUserRealm(alice))
	pts := ClaimPoints(cross(cur), qid, 1, "alice-salt")
	// Streak becomes 3 -> bonus (3-1)*10 = 20, plus early bonus 20.
	uassert.Equal(t, BasePoints+20+EarlyBonus, pts)
	uassert.Equal(t, 3, getPlayer(alice).Streak)
	uassert.Equal(t, 3, getPlayer(alice).BestStreak)
}

func TestNonCuratorRejected(cur realm, t *testing.T) {
	defer resetTestState()
	setupCurator(cur, t)
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("mallory")))
	uassert.AbortsWithMessage(t, cur, "only the curator can do that", func() {
		AddQuestion(cross(cur), "Q?", "a", "b", "c", "d", HashAnswer(0, "s"), "Cat")
	})
	uassert.AbortsWithMessage(t, cur, "only the curator can do that", func() {
		ScheduleQuestion(cross(cur), 1, today())
	})
	uassert.AbortsWithMessage(t, cur, "only the curator can do that", func() {
		RevealAnswer(cross(cur), 1, 0, "s")
	})
}

func TestScheduleRules(cur realm, t *testing.T) {
	defer resetTestState()
	setupCurator(cur, t)
	id1 := AddQuestion(cross(cur), "Q1?", "a", "b", "c", "d", HashAnswer(0, "s"), "Cat")
	id2 := AddQuestion(cross(cur), "Q2?", "a", "b", "c", "d", HashAnswer(0, "s"), "Cat")
	ScheduleQuestion(cross(cur), id1, today())
	uassert.AbortsWithMessage(t, cur, "that day already has a question", func() {
		ScheduleQuestion(cross(cur), id2, today())
	})
	uassert.AbortsWithMessage(t, cur, "question already scheduled", func() {
		ScheduleQuestion(cross(cur), id1, addDays(today(), 1))
	})
	uassert.AbortsWithMessage(t, cur, "cannot schedule in the past", func() {
		ScheduleQuestion(cross(cur), id2, prevDay(today()))
	})
	uassert.AbortsWithMessage(t, cur, "question not found", func() {
		ScheduleQuestion(cross(cur), 999, addDays(today(), 1))
	})
}

func TestSeasonPotSplit(cur realm, t *testing.T) {
	defer resetTestState()
	setupCurator(cur, t)
	pkgAddr := chain.PackageAddress("gno.land/r/g1wr2vef4r0grmzpxhepnzwutg9eeaacv2rxavxr/taverntrivia")
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 100000000}})

	creator := testutils.TestAddress("creator")
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000003}})
	sid := CreateSeason(cross(cur), "Opening Week", 1)
	uassert.Equal(t, int64(1000003), SeasonPot(sid))

	// Three players score through today's demo question.
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("curator")))
	qid := addDemoToday(cur)
	names := []string{"alice", "bob", "carol"}
	for _, n := range names {
		testing.SetRealm(testing.NewUserRealm(testutils.TestAddress(n)))
		CommitAnswer(cross(cur), qid, HashAnswer(1, n+"-salt"))
	}
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("curator")))
	RevealAnswer(cross(cur), qid, 1, "curator-salt")
	for _, n := range names {
		testing.SetRealm(testing.NewUserRealm(testutils.TestAddress(n)))
		ClaimPoints(cross(cur), qid, 1, n+"-salt")
	}
	// All three scored 120; tie-break is address order. Force distinct
	// season points white-box to test the split math exactly.
	seasonPoints.Set(pad(sid)+":"+testutils.TestAddress("alice").String(), 300)
	seasonPoints.Set(pad(sid)+":"+testutils.TestAddress("bob").String(), 200)
	seasonPoints.Set(pad(sid)+":"+testutils.TestAddress("carol").String(), 100)

	// Season still running today.
	uassert.AbortsWithMessage(t, cur, "season is still running", func() {
		EndSeason(cross(cur), sid)
	})
	// White-box: move the season window into the past.
	s := getSeason(sid)
	s.StartDay = prevDay(today())
	s.EndDay = prevDay(today())
	EndSeason(cross(cur), sid)
	uassert.True(t, s.Ended)
	uassert.Equal(t, 3, len(s.Prizes))
	// 50/30/20 of 1,000,003 = 500001/300000/200000, dust 2 to rank 1.
	uassert.Equal(t, testutils.TestAddress("alice"), s.Prizes[0].Addr)
	uassert.Equal(t, int64(500003), s.Prizes[0].Amount)
	uassert.Equal(t, int64(300000), s.Prizes[1].Amount)
	uassert.Equal(t, int64(200000), s.Prizes[2].Amount)

	// Withdraw pays exactly once.
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("alice")))
	amt := WithdrawPrize(cross(cur), sid)
	uassert.Equal(t, int64(500003), amt)
	uassert.AbortsWithMessage(t, cur, "prize already withdrawn", func() {
		WithdrawPrize(cross(cur), sid)
	})
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("mallory")))
	uassert.AbortsWithMessage(t, cur, "no prize for this address in this season", func() {
		WithdrawPrize(cross(cur), sid)
	})
}

func TestSeasonRefundNoScorers(cur realm, t *testing.T) {
	defer resetTestState()
	setupCurator(cur, t)
	pkgAddr := chain.PackageAddress("gno.land/r/g1wr2vef4r0grmzpxhepnzwutg9eeaacv2rxavxr/taverntrivia")
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 100000000}})

	creator := testutils.TestAddress("creator")
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{{"ugnot", 500000}})
	sid := CreateSeason(cross(cur), "Empty Season", 1)
	s := getSeason(sid)
	s.StartDay = prevDay(today())
	s.EndDay = prevDay(today())
	EndSeason(cross(cur), sid)
	uassert.Equal(t, 1, len(s.Prizes))
	uassert.Equal(t, creator, s.Prizes[0].Addr)
	uassert.Equal(t, int64(500000), s.Prizes[0].Amount)
	amt := WithdrawPrize(cross(cur), sid)
	uassert.Equal(t, int64(500000), amt)
}

func TestCreateSeasonValidation(cur realm, t *testing.T) {
	defer resetTestState()
	setupCurator(cur, t)
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("creator")))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, "send ugnot with the call to fund the season pot", func() {
		CreateSeason(cross(cur), "No Pot", 7)
	})
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	uassert.AbortsWithMessage(t, cur, "season length must be 1..30 days", func() {
		CreateSeason(cross(cur), "Too Long", 31)
	})
}

func TestProposeApproveFlow(cur realm, t *testing.T) {
	defer resetTestState()
	setupCurator(cur, t)
	author := testutils.TestAddress("author")
	testing.SetRealm(testing.NewUserRealm(author))
	pid := ProposeQuestion(cross(cur), "What is 2+2?", "3", "4", "5", "6", HashAnswer(1, "author-salt"), "Math")
	uassert.Equal(t, 1, pid)

	// Non-curator cannot approve.
	uassert.AbortsWithMessage(t, cur, "only the curator can do that", func() {
		ApproveProposal(cross(cur), pid)
	})

	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("curator")))
	qid := ApproveProposal(cross(cur), pid)
	uassert.Equal(t, author, getQuestion(qid).Proposer)
	uassert.AbortsWithMessage(t, cur, "proposal already decided", func() {
		ApproveProposal(cross(cur), pid)
	})

	// Rejection path.
	testing.SetRealm(testing.NewUserRealm(author))
	pid2 := ProposeQuestion(cross(cur), "Bad?", "a", "b", "c", "d", HashAnswer(0, "s"), "X")
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("curator")))
	RejectProposal(cross(cur), pid2)
	uassert.AbortsWithMessage(t, cur, "proposal already decided", func() {
		RejectProposal(cross(cur), pid2)
	})
}

func TestSeedDemo(cur realm, t *testing.T) {
	defer resetTestState()
	setupCurator(cur, t)
	SeedDemo(cross(cur))
	uassert.Equal(t, 3, QuestionCount())
	q := todayQuestion()
	uassert.True(t, q != nil)
	uassert.True(t, q.Demo)
	// Demo reveal needs at least one commit.
	uassert.AbortsWithMessage(t, cur, "too early to reveal: wait until the day after the question", func() {
		RevealAnswer(cross(cur), q.ID, 1, "demo-salt-1")
	})
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("alice")))
	CommitAnswer(cross(cur), q.ID, HashAnswer(1, "alice-salt"))
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("curator")))
	RevealAnswer(cross(cur), q.ID, 1, "demo-salt-1")
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("alice")))
	pts := ClaimPoints(cross(cur), q.ID, 1, "alice-salt")
	uassert.Equal(t, BasePoints+EarlyBonus, pts)
}

func TestRenderSmoke(cur realm, t *testing.T) {
	defer resetTestState()
	setupCurator(cur, t)
	SeedDemo(cross(cur))
	home := Render("")
	uassert.True(t, len(home) > 100)
	uassert.True(t, len(Render("how")) > 100)
	uassert.True(t, len(Render("bank")) > 50)
	uassert.True(t, len(Render("q/1")) > 50)
	uassert.True(t, len(Render("p/"+testutils.TestAddress("alice").String())) > 20)
}
