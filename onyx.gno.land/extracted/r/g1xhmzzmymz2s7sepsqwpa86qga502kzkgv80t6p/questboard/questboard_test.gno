package questboard

import (
	"chain"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/g1xhmzzmymz2s7sepsqwpa86qga502kzkgv80t6p/quest"
)

var (
	posterAddr   = testutils.TestAddress("poster")
	claimantAddr = testutils.TestAddress("claimant")
	strangerAddr = testutils.TestAddress("stranger")
	pkgAddr      = chain.PackageAddress("gno.land/r/g1xhmzzmymz2s7sepsqwpa86qga502kzkgv80t6p/questboard")
)

func resetState() {
	quests = nil
	receipts = nil
	stats = map[address]*quest.Stats{}
	liability = 0
	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: "ugnot", Amount: 1000000000}})
}

// NOTE: testing.SetRealm must be called in the same function frame as
// the cross call that follows it — wrapping it in a helper loses the
// switch. Always inline it, as the example suites do.

func postDefault(cur realm) uint64 {
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 5000000}})
	return postQuest(cross(cur), "Sweep the tavern floor", "Every corner.", 5000000, 200, 50)
}

func TestHappyPathSettles(cur realm, t *testing.T) {
	defer resetState()
	resetState()
	testing.SetHeight(100)

	id := postDefault(cur)
	uassert.Equal(t, uint64(1), id)
	uassert.Equal(t, int64(5000000), Liability())
	uassert.Equal(t, 1, QuestCount())

	testing.SetRealm(testing.NewUserRealm(claimantAddr))
	ClaimQuest(cross(cur), id)

	testing.SetRealm(testing.NewUserRealm(strangerAddr))
	uassert.AbortsWithMessage(t, cur, "only the claimant can submit",
		func() { SubmitQuest(cross(cur), id, "proof") })
	testing.SetRealm(testing.NewUserRealm(claimantAddr))
	SubmitQuest(cross(cur), id, "https://example.com/swept")

	uassert.AbortsWithMessage(t, cur, "only the poster can approve",
		func() { ApproveQuest(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	ApproveQuest(cross(cur), id)

	q := quests[0]
	uassert.Equal(t, "paid", q.Status.String())
	uassert.Equal(t, int64(0), Liability())
	uassert.Equal(t, 1, len(receipts))
	uassert.Equal(t, claimantAddr, receipts[0].Claimant)
	uassert.Equal(t, 1, stats[claimantAddr].Completed)
	uassert.Equal(t, int64(5000000), stats[claimantAddr].Earned)
	uassert.Equal(t, 1, stats[posterAddr].Funded)
}

func TestWrongSendAborts(cur realm, t *testing.T) {
	defer resetState()
	resetState()
	testing.SetHeight(100)
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 4000000}})
	uassert.AbortsWithMessage(t, cur, "send exactly the reward in ugnot",
		func() { postQuest(cross(cur), "T", "", 5000000, 200, 50) })
	testing.SetOriginSend(chain.Coins{{Denom: "ufoo", Amount: 5000000}})
	uassert.AbortsWithMessage(t, cur, "send exactly the reward in ugnot",
		func() { postQuest(cross(cur), "T", "", 5000000, 200, 50) })
	uassert.Equal(t, 0, QuestCount())
	uassert.Equal(t, int64(0), Liability())
}

func TestReviewTimeoutPaysClaimant(cur realm, t *testing.T) {
	defer resetState()
	resetState()
	testing.SetHeight(100)
	id := postDefault(cur)

	testing.SetRealm(testing.NewUserRealm(claimantAddr))
	ClaimQuest(cross(cur), id)
	testing.SetHeight(150)
	SubmitQuest(cross(cur), id, "done") // review deadline = 200

	testing.SetHeight(200)
	uassert.AbortsWithMessage(t, cur, "review period is still running",
		func() { ResolveTimeout(cross(cur), id) })

	testing.SetHeight(201)
	ResolveTimeout(cross(cur), id)
	uassert.Equal(t, "paid", quests[0].Status.String())
	uassert.Equal(t, int64(0), Liability())
	uassert.Equal(t, 1, len(receipts))
}

func TestExpireRefundsPoster(cur realm, t *testing.T) {
	defer resetState()
	resetState()
	testing.SetHeight(100)
	id := postDefault(cur)

	testing.SetRealm(testing.NewUserRealm(claimantAddr))
	ClaimQuest(cross(cur), id) // squatted claim

	testing.SetHeight(200)
	uassert.AbortsWithMessage(t, cur, "quest deadline has not passed",
		func() { ExpireQuest(cross(cur), id) })

	testing.SetHeight(201)
	testing.SetRealm(testing.NewUserRealm(strangerAddr)) // anyone may expire
	ExpireQuest(cross(cur), id)
	uassert.Equal(t, "expired", quests[0].Status.String())
	uassert.Equal(t, int64(0), Liability())
	uassert.Equal(t, 0, len(receipts))
}

func TestRejectReopensThenSettles(cur realm, t *testing.T) {
	defer resetState()
	resetState()
	testing.SetHeight(100)
	id := postDefault(cur)

	testing.SetRealm(testing.NewUserRealm(claimantAddr))
	ClaimQuest(cross(cur), id)
	SubmitQuest(cross(cur), id, "v1")

	testing.SetRealm(testing.NewUserRealm(posterAddr))
	RejectQuest(cross(cur), id)
	q := quests[0]
	uassert.Equal(t, "open", q.Status.String())
	uassert.Equal(t, 1, q.Rejections)
	uassert.Equal(t, int64(5000000), Liability()) // escrow untouched by rejection

	testing.SetRealm(testing.NewUserRealm(strangerAddr))
	ClaimQuest(cross(cur), id)
	SubmitQuest(cross(cur), id, "v2")
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	ApproveQuest(cross(cur), id)
	uassert.Equal(t, "paid", q.Status.String())
	uassert.Equal(t, strangerAddr, receipts[0].Claimant)
}

func TestCancelOnlyWhenOpen(cur realm, t *testing.T) {
	defer resetState()
	resetState()
	testing.SetHeight(100)
	id := postDefault(cur)

	testing.SetRealm(testing.NewUserRealm(claimantAddr))
	ClaimQuest(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	uassert.AbortsWithMessage(t, cur, "only an open quest can be cancelled",
		func() { CancelQuest(cross(cur), id) })
	uassert.Equal(t, int64(5000000), Liability())
}

func TestRenderBoard(cur realm, t *testing.T) {
	defer resetState()
	resetState()
	testing.SetHeight(100)
	postDefault(cur)
	out := Render("")
	uassert.True(t, len(out) > 0)
	uassert.True(t, Render("quest/1") != "no such quest")
	uassert.Equal(t, "no such quest", Render("quest/99"))
}
