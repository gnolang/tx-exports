package pledgepoll

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func resetStateForTest() {
	polls = avl.NewTree()
	nextPollID = 1
	totalLifetimeStaked = 0
	totalLifetimeRefunded = 0
	totalVotesCast = 0
}

func TestCalcQuadraticPowerMath(cur realm, t *testing.T) {
	uassert.Equal(t, int64(0), CalcQuadraticPower(0))
	uassert.Equal(t, int64(0), CalcQuadraticPower(999999))
	uassert.Equal(t, int64(1), CalcQuadraticPower(1000000))     // 1 GNOT -> 1 vote
	uassert.Equal(t, int64(1), CalcQuadraticPower(3999999))     // 3.99 GNOT -> 1 vote
	uassert.Equal(t, int64(2), CalcQuadraticPower(4000000))     // 4 GNOT -> 2 votes
	uassert.Equal(t, int64(2), CalcQuadraticPower(8999999))     // 8.99 GNOT -> 2 votes
	uassert.Equal(t, int64(3), CalcQuadraticPower(9000000))     // 9 GNOT -> 3 votes
	uassert.Equal(t, int64(5), CalcQuadraticPower(25000000))    // 25 GNOT -> 5 votes
	uassert.Equal(t, int64(10), CalcQuadraticPower(100000000))  // 100 GNOT -> 10 votes (100x stake -> 10x power)
	uassert.Equal(t, int64(31), CalcQuadraticPower(1000000000)) // 1000 GNOT -> 31 votes
}

func TestCreatePollAndCSVValidation(cur realm, t *testing.T) {
	resetStateForTest()
	creator := testutils.TestAddress("creator")
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginCaller(creator)

	id1 := CreatePollCSV(cross(cur), "Q2 Grant Focus", "Choose ecosystem priority", "Dev Tooling | Core Security | Mobile Wallet", 48)
	uassert.Equal(t, uint64(1), id1)

	id2 := CreatePoll(cross(cur), "Fee Switch", "Adjust base fee?", []string{"Keep", "Lower"}, 24)
	uassert.Equal(t, uint64(2), id2)

	p1 := mustGetPoll(id1)
	uassert.Equal(t, 3, len(p1.Options))
	uassert.Equal(t, "Dev Tooling", p1.Options[0].Label)
	uassert.Equal(t, "Core Security", p1.Options[1].Label)
	uassert.Equal(t, "Mobile Wallet", p1.Options[2].Label)
	uassert.Equal(t, PollStatusOpen, p1.Status)

	uassert.AbortsWithMessage(t, cur, "poll title is required", func() {
		CreatePollCSV(cross(cur), "   ", "desc", "A|B", 24)
	})
	uassert.AbortsWithMessage(t, cur, "poll must have between 2 and 6 options", func() {
		CreatePollCSV(cross(cur), "Too Few", "desc", "OnlyOne", 24)
	})
	uassert.AbortsWithMessage(t, cur, "poll must have between 2 and 6 options", func() {
		CreatePollCSV(cross(cur), "Too Many", "desc", "A|B|C|D|E|F|G", 24)
	})
	uassert.AbortsWithMessage(t, cur, "poll options cannot be empty", func() {
		CreatePollCSV(cross(cur), "Blank Opt", "desc", "A| |C", 24)
	})
	uassert.AbortsWithMessage(t, cur, "duplicate poll option", func() {
		CreatePollCSV(cross(cur), "Dup Opt", "desc", "Alpha|alpha", 24)
	})
	uassert.AbortsWithMessage(t, cur, "duration must be between 1 and 2160 hours", func() {
		CreatePollCSV(cross(cur), "Bad Dur", "desc", "A|B", 0)
	})
}

func TestQuadraticVotingAntiWhale(cur realm, t *testing.T) {
	resetStateForTest()
	realmAddr := cur.Address()
	creator := testutils.TestAddress("creator")
	whale := testutils.TestAddress("whale")
	c1 := testutils.TestAddress("community1")
	c2 := testutils.TestAddress("community2")
	c3 := testutils.TestAddress("community3")
	c4 := testutils.TestAddress("community4")
	small := testutils.TestAddress("smallvoter")

	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginCaller(creator)
	pollID := CreatePollCSV(cross(cur), "Protocol Treasury", "Where should treasury go?", "Whale Option|Community Option|Reserve", 48)

	// Whale stakes 100 GNOT -> 10 quadratic votes on Option 0
	whaleCoins := chain.NewCoins(chain.NewCoin("ugnot", 100000000))
	testing.SetRealm(testing.NewUserRealm(whale))
	testing.SetOriginCaller(whale)
	testing.SetOriginSend(whaleCoins)
	testing.IssueCoins(realmAddr, whaleCoins)
	whalePower := Vote(cross(cur), pollID, 0)
	uassert.Equal(t, int64(10), whalePower)

	// Small voter stakes 1 GNOT -> 1 quadratic vote on Option 2
	smallCoins := chain.NewCoins(chain.NewCoin("ugnot", 1000000))
	testing.SetRealm(testing.NewUserRealm(small))
	testing.SetOriginCaller(small)
	testing.SetOriginSend(smallCoins)
	testing.IssueCoins(realmAddr, smallCoins)
	smallPower := Vote(cross(cur), pollID, 2)
	uassert.Equal(t, int64(1), smallPower)

	// Four community voters each stake 9 GNOT -> 3 votes each = 12 votes total (36 GNOT total < 100 GNOT!)
	nineGnot := chain.NewCoins(chain.NewCoin("ugnot", 9000000))
	for _, voter := range []address{c1, c2, c3, c4} {
		testing.SetRealm(testing.NewUserRealm(voter))
		testing.SetOriginCaller(voter)
		testing.SetOriginSend(nineGnot)
		testing.IssueCoins(realmAddr, nineGnot)
		pw := Vote(cross(cur), pollID, 1)
		uassert.Equal(t, int64(3), pw)
	}

	p := mustGetPoll(pollID)
	uassert.Equal(t, int64(10), p.Options[0].QuadraticScore)
	uassert.Equal(t, int64(12), p.Options[1].QuadraticScore)
	uassert.Equal(t, int64(1), p.Options[2].QuadraticScore)
	uassert.Equal(t, 1, p.WinningOptionIdx) // Community Option beats Whale Option 12 vs 10!
	uassert.Equal(t, int64(137000000), p.TotalStaked)
	uassert.Equal(t, int64(23), p.TotalQuadraticScore)
	uassert.Equal(t, int64(6), p.TotalVoters)
}

func TestDoubleVoteAborts(cur realm, t *testing.T) {
	resetStateForTest()
	realmAddr := cur.Address()
	creator := testutils.TestAddress("creator")
	alice := testutils.TestAddress("alice")

	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginCaller(creator)
	pollID := CreatePollCSV(cross(cur), "Theme Choice", "Pick UI theme", "Dark|Light", 24)

	coins := chain.NewCoins(chain.NewCoin("ugnot", 4000000))
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(coins)
	testing.IssueCoins(realmAddr, coins)
	power := Vote(cross(cur), pollID, 0)
	uassert.Equal(t, int64(2), power)

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(coins)
	uassert.AbortsWithMessage(t, cur, "already voted in this poll", func() {
		Vote(cross(cur), pollID, 1)
	})
}

func TestInvalidOptionAndStakeValidation(cur realm, t *testing.T) {
	resetStateForTest()
	creator := testutils.TestAddress("creator")
	bob := testutils.TestAddress("bob")

	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginCaller(creator)
	pollID := CreatePollCSV(cross(cur), "Validation Poll", "Test bounds", "Yes|No", 24)

	validCoins := chain.NewCoins(chain.NewCoin("ugnot", 1000000))

	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	testing.SetOriginSend(validCoins)
	uassert.AbortsWithMessage(t, cur, "invalid option index", func() {
		Vote(cross(cur), pollID, -1)
	})

	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	testing.SetOriginSend(validCoins)
	uassert.AbortsWithMessage(t, cur, "invalid option index", func() {
		Vote(cross(cur), pollID, 2)
	})

	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 999999)))
	uassert.AbortsWithMessage(t, cur, "minimum stake is 1000000 ugnot", func() {
		Vote(cross(cur), pollID, 0)
	})

	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, "minimum stake is 1000000 ugnot", func() {
		Vote(cross(cur), pollID, 0)
	})

	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("uatom", 5000000)))
	uassert.AbortsWithMessage(t, cur, "only ugnot stake accepted", func() {
		Vote(cross(cur), pollID, 0)
	})
}

func TestClosePollAuthorizationAndDeadline(cur realm, t *testing.T) {
	resetStateForTest()
	creator := testutils.TestAddress("creator")
	stranger := testutils.TestAddress("stranger")

	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginCaller(creator)
	pollID := CreatePollCSV(cross(cur), "Short Poll", "1 hour poll", "Option A|Option B", 1)

	// Non-creator cannot close before deadline
	testing.SetRealm(testing.NewUserRealm(stranger))
	testing.SetOriginCaller(stranger)
	uassert.AbortsWithMessage(t, cur, "only creator can close poll before deadline", func() {
		ClosePoll(cross(cur), pollID)
	})

	// Advance time past 1 hour (721 blocks * 5 seconds = 3605 seconds > 3600s)
	testing.SkipHeights(721)

	// Voting after deadline expires aborts
	coins := chain.NewCoins(chain.NewCoin("ugnot", 1000000))
	testing.SetRealm(testing.NewUserRealm(stranger))
	testing.SetOriginCaller(stranger)
	testing.SetOriginSend(coins)
	uassert.AbortsWithMessage(t, cur, "poll voting window expired", func() {
		Vote(cross(cur), pollID, 0)
	})

	// Now anyone (stranger) can close the expired poll
	testing.SetRealm(testing.NewUserRealm(stranger))
	testing.SetOriginCaller(stranger)
	ClosePoll(cross(cur), pollID)

	p := mustGetPoll(pollID)
	uassert.Equal(t, PollStatusClosed, p.Status)

	// Double close aborts
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginCaller(creator)
	uassert.AbortsWithMessage(t, cur, "poll already closed", func() {
		ClosePoll(cross(cur), pollID)
	})

	// Voting on closed poll aborts
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginCaller(creator)
	testing.SetOriginSend(coins)
	uassert.AbortsWithMessage(t, cur, "poll is closed", func() {
		Vote(cross(cur), pollID, 0)
	})
}

func TestCloseAndFullStakeRefund(cur realm, t *testing.T) {
	resetStateForTest()
	realmAddr := cur.Address()
	roBanker := banker.NewReadonlyBanker()
	creator := testutils.TestAddress("refund_creator")
	alice := testutils.TestAddress("refund_alice")
	bob := testutils.TestAddress("refund_bob")

	realmBefore := roBanker.GetCoin(realmAddr, "ugnot")
	aliceBefore := roBanker.GetCoin(alice, "ugnot")
	bobBefore := roBanker.GetCoin(bob, "ugnot")

	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginCaller(creator)
	pollID := CreatePollCSV(cross(cur), "Refundable Governance", "Zero-cost conviction poll", "Approve|Reject", 24)

	// Alice stakes 9 GNOT -> 3 votes
	aliceStake := int64(9000000)
	aliceCoins := chain.NewCoins(chain.NewCoin("ugnot", aliceStake))
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(aliceCoins)
	testing.IssueCoins(realmAddr, aliceCoins)
	uassert.Equal(t, int64(3), Vote(cross(cur), pollID, 0))

	// Bob stakes 16 GNOT -> 4 votes
	bobStake := int64(16000000)
	bobCoins := chain.NewCoins(chain.NewCoin("ugnot", bobStake))
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	testing.SetOriginSend(bobCoins)
	testing.IssueCoins(realmAddr, bobCoins)
	uassert.Equal(t, int64(4), Vote(cross(cur), pollID, 1))

	uassert.Equal(t, realmBefore+aliceStake+bobStake, roBanker.GetCoin(realmAddr, "ugnot"))

	// Creator closes poll
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginCaller(creator)
	ClosePoll(cross(cur), pollID)

	p := mustGetPoll(pollID)
	uassert.Equal(t, PollStatusClosed, p.Status)
	uassert.Equal(t, 1, p.WinningOptionIdx)

	// Alice claims 100% refund
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(chain.Coins{})
	refundedAlice := ClaimStakeRefund(cross(cur), pollID)
	uassert.Equal(t, aliceStake, refundedAlice)
	uassert.Equal(t, aliceBefore+aliceStake, roBanker.GetCoin(alice, "ugnot"))
	uassert.Equal(t, realmBefore+bobStake, roBanker.GetCoin(realmAddr, "ugnot"))

	// Bob claims 100% refund
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	testing.SetOriginSend(chain.Coins{})
	refundedBob := ClaimStakeRefund(cross(cur), pollID)
	uassert.Equal(t, bobStake, refundedBob)
	uassert.Equal(t, bobBefore+bobStake, roBanker.GetCoin(bob, "ugnot"))
	uassert.Equal(t, realmBefore, roBanker.GetCoin(realmAddr, "ugnot"))

	uassert.Equal(t, aliceStake+bobStake, p.TotalRefunded)
	uassert.Equal(t, aliceStake+bobStake, totalLifetimeRefunded)
}

func TestPrematureRefundAborts(cur realm, t *testing.T) {
	resetStateForTest()
	realmAddr := cur.Address()
	creator := testutils.TestAddress("prem_creator")
	alice := testutils.TestAddress("prem_alice")

	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginCaller(creator)
	pollID := CreatePollCSV(cross(cur), "Open Poll", "Still open", "Yes|No", 48)

	coins := chain.NewCoins(chain.NewCoin("ugnot", 4000000))
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(coins)
	testing.IssueCoins(realmAddr, coins)
	Vote(cross(cur), pollID, 0)

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, "poll must be closed before claiming refund", func() {
		ClaimStakeRefund(cross(cur), pollID)
	})
}

func TestDoubleRefundAndNonVoterAborts(cur realm, t *testing.T) {
	resetStateForTest()
	realmAddr := cur.Address()
	creator := testutils.TestAddress("dr_creator")
	alice := testutils.TestAddress("dr_alice")
	bystander := testutils.TestAddress("dr_bystander")

	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginCaller(creator)
	pollID := CreatePollCSV(cross(cur), "Double Refund Guard", "CEI test", "A|B", 24)

	coins := chain.NewCoins(chain.NewCoin("ugnot", 9000000))
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(coins)
	testing.IssueCoins(realmAddr, coins)
	Vote(cross(cur), pollID, 0)

	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginCaller(creator)
	ClosePoll(cross(cur), pollID)

	// Non-voter aborts
	testing.SetRealm(testing.NewUserRealm(bystander))
	testing.SetOriginCaller(bystander)
	uassert.AbortsWithMessage(t, cur, "no vote found for caller", func() {
		ClaimStakeRefund(cross(cur), pollID)
	})

	// First refund succeeds
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(chain.Coins{})
	uassert.Equal(t, int64(9000000), ClaimStakeRefund(cross(cur), pollID))

	// Second refund aborts
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	uassert.AbortsWithMessage(t, cur, "stake already refunded", func() {
		ClaimStakeRefund(cross(cur), pollID)
	})
}

func TestRenderRoutesAndJSONQueries(cur realm, t *testing.T) {
	resetStateForTest()
	realmAddr := cur.Address()
	creator := testutils.TestAddress("render_creator")
	alice := testutils.TestAddress("render_alice")

	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginCaller(creator)
	pollID := CreatePollCSV(cross(cur), "Roadmap Priority", "Pick next milestone", "IBC Bridge|SDK v2|Mobile UX", 72)

	coins := chain.NewCoins(chain.NewCoin("ugnot", 25000000)) // 25 GNOT -> 5 votes
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(coins)
	testing.IssueCoins(realmAddr, coins)
	Vote(cross(cur), pollID, 1)

	home := Render("")
	uassert.True(t, strings.Contains(home, "PledgePoll"))
	uassert.True(t, strings.Contains(home, "Roadmap Priority"))
	uassert.True(t, strings.Contains(home, "SDK v2"))

	detail := Render("poll/1")
	uassert.True(t, strings.Contains(detail, "Poll #1: Roadmap Priority"))
	uassert.True(t, strings.Contains(detail, "Quadratic Conviction Chart"))
	uassert.True(t, strings.Contains(detail, "█"))
	uassert.True(t, strings.Contains(detail, "5 qv"))
	uassert.True(t, strings.Contains(detail, "ClaimStakeRefund"))

	help := Render("help")
	uassert.True(t, strings.Contains(help, "Protocol Help & CLI Guide"))
	uassert.True(t, strings.Contains(help, "100% refunded"))

	notFound := Render("poll/999")
	uassert.True(t, strings.Contains(notFound, "Not Found"))

	unknown := Render("does-not-exist")
	uassert.True(t, strings.Contains(unknown, "Unknown Route"))

	pollJSON := GetPollJSON(pollID)
	uassert.True(t, strings.Contains(pollJSON, `"title":"Roadmap Priority"`))
	uassert.True(t, strings.Contains(pollJSON, `"winningOptionIdx":1`))
	uassert.True(t, strings.Contains(pollJSON, `"winningOptionLabel":"SDK v2"`))
	uassert.True(t, strings.Contains(pollJSON, `"quadraticVotes":5`))

	boardJSON := GetBoardJSON()
	uassert.True(t, strings.Contains(boardJSON, `"pollCount":1`))
	uassert.True(t, strings.Contains(boardJSON, `"openCount":1`))
	uassert.True(t, strings.Contains(boardJSON, `"totalVotesCast":1`))
	uassert.True(t, strings.Contains(boardJSON, `"totalLifetimeStakedUgnot":25000000`))
}
