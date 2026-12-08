package board

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	poster = testutils.TestAddress("poster")
	worker = testutils.TestAddress("worker")
	other  = testutils.TestAddress("other")
)

func resetState() {
	bounties = avl.Tree{}
	reputation = avl.Tree{}
	bountyCounter = 0
	stats = Stats{}
}

func realmAddr() address {
	return chain.PackageAddress("gno.land/r/g15wuuukdm97pu2u9ukpjs6yss96we6zncyvn4rs/questboard/board")
}

func fundRealm(amount int64) {
	testing.IssueCoins(realmAddr(), chain.Coins{{Denom: "ugnot", Amount: amount}})
}

func balanceOf(a address) int64 {
	return banker.NewReadonlyBanker().GetCoin(a, "ugnot")
}

// mustPost calls PostBounty as the realm already set by the caller
// (SetRealm + SetOriginSend must be done directly in the test function,
// because SetRealm mutates the test frame's cur in place).
func mustPost(cur realm, t *testing.T, reward int64) string {
	id, err := PostBounty(cross(cur), "Fix the docs", "Update the README", "docs,beginner", 7, 14)
	uassert.NoError(t, err)
	b, _ := GetBounty(id)
	uassert.Equal(t, int(reward), int(b.Reward))
	return id
}

func TestPostBounty(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 5_000_000}})
	id := mustPost(cur, t, 5_000_000)
	uassert.Equal(t, "b000001", id)

	b, ok := GetBounty(id)
	uassert.True(t, ok)
	uassert.Equal(t, "Fix the docs", b.Title)
	uassert.Equal(t, poster.String(), b.Poster)
	uassert.Equal(t, "Open", b.Status.String())
	uassert.Equal(t, 5_000_000, int(b.Reward))

	s := GetStats()
	uassert.Equal(t, 1, s.TotalPosted)
	uassert.Equal(t, 5_000_000, int(s.TotalEscrowed))

	open := ListOpen(10)
	uassert.Equal(t, 1, len(open))
	uassert.Equal(t, id, open[0].ID)

	p := GetProfile(poster.String())
	uassert.Equal(t, 1, p.Posted)
}

func TestPostBountyRejectsBadInput(cur realm, t *testing.T) {
	resetState()
	// Short title.
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 5_000_000}})
	_, err := PostBounty(cross(cur), "ab", "desc", "docs", 7, 14)
	uassert.Error(t, err)
	// Reward below minimum.
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 500_000}})
	_, err = PostBounty(cross(cur), "Fix the docs", "desc", "docs", 7, 14)
	uassert.Error(t, err)
	// Wrong denom.
	testing.SetOriginSend(chain.Coins{{Denom: "uatom", Amount: 5_000_000}})
	_, err = PostBounty(cross(cur), "Fix the docs", "desc", "docs", 7, 14)
	uassert.Error(t, err)
	// No send at all.
	testing.SetOriginSend(chain.Coins{})
	_, err = PostBounty(cross(cur), "Fix the docs", "desc", "docs", 7, 14)
	uassert.Error(t, err)
	// Too many tags.
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 5_000_000}})
	_, err = PostBounty(cross(cur), "Fix the docs", "desc", "a,b,c,d,e,f", 7, 14)
	uassert.Error(t, err)
	uassert.Equal(t, 0, GetStats().TotalPosted)
}

func TestClaimSubmitApprovePays(cur realm, t *testing.T) {
	resetState()
	fundRealm(100_000_000)
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 5_000_000}})
	id := mustPost(cur, t, 5_000_000)

	testing.SetRealm(testing.NewUserRealm(worker))
	uassert.NoError(t, Claim(cross(cur), id))
	uassert.NoError(t, SubmitWork(cross(cur), id, "https://github.com/example/pr/1", "Done"))

	testing.SetRealm(testing.NewUserRealm(poster))
	uassert.NoError(t, Approve(cross(cur), id))

	b, _ := GetBounty(id)
	uassert.Equal(t, "Paid", b.Status.String())
	uassert.Equal(t, 5_000_000, int(balanceOf(worker)))
	uassert.Equal(t, 1, GetStats().TotalPaid)
	uassert.Equal(t, 0, int(GetStats().TotalEscrowed))

	p := GetProfile(worker.String())
	uassert.Equal(t, 1, p.Completed)
	uassert.Equal(t, 5_000_000, int(p.Earned))
}

func TestClaimRules(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 5_000_000}})
	id := mustPost(cur, t, 5_000_000)

	// Poster cannot claim their own bounty.
	uassert.Error(t, Claim(cross(cur), id))
	// Another user can.
	testing.SetRealm(testing.NewUserRealm(worker))
	uassert.NoError(t, Claim(cross(cur), id))
	// Double claim fails.
	testing.SetRealm(testing.NewUserRealm(other))
	uassert.Error(t, Claim(cross(cur), id))
	// Unknown bounty fails.
	uassert.Error(t, Claim(cross(cur), "b999999"))
}

func TestSubmitRules(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 5_000_000}})
	id := mustPost(cur, t, 5_000_000)
	testing.SetRealm(testing.NewUserRealm(worker))
	uassert.NoError(t, Claim(cross(cur), id))

	// Non-worker cannot submit.
	testing.SetRealm(testing.NewUserRealm(other))
	uassert.Error(t, SubmitWork(cross(cur), id, "https://github.com/example/pr/1", "Done"))
	// Non-https submission is rejected.
	testing.SetRealm(testing.NewUserRealm(worker))
	uassert.Error(t, SubmitWork(cross(cur), id, "http://example.com", "Done"))
	uassert.NoError(t, SubmitWork(cross(cur), id, "https://github.com/example/pr/1", "Done"))
}

func TestRejectTwiceReleases(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 5_000_000}})
	id := mustPost(cur, t, 5_000_000)
	testing.SetRealm(testing.NewUserRealm(worker))
	uassert.NoError(t, Claim(cross(cur), id))
	uassert.NoError(t, SubmitWork(cross(cur), id, "https://github.com/example/pr/1", "Done"))

	testing.SetRealm(testing.NewUserRealm(poster))
	uassert.NoError(t, Reject(cross(cur), id, "needs more tests"))
	b, _ := GetBounty(id)
	uassert.Equal(t, "Claimed", b.Status.String())
	uassert.Equal(t, 1, b.RejectionCount)

	testing.SetRealm(testing.NewUserRealm(worker))
	uassert.NoError(t, SubmitWork(cross(cur), id, "https://github.com/example/pr/2", "Fixed"))
	testing.SetRealm(testing.NewUserRealm(poster))
	uassert.NoError(t, Reject(cross(cur), id, "still not right"))
	b, _ = GetBounty(id)
	uassert.Equal(t, "Open", b.Status.String())
	uassert.Equal(t, "", b.Worker)
	// Escrow is still locked for the next worker.
	uassert.Equal(t, 5_000_000, int(GetStats().TotalEscrowed))
	// A different worker can now claim it.
	testing.SetRealm(testing.NewUserRealm(other))
	uassert.NoError(t, Claim(cross(cur), id))
}

func TestCancelRefunds(cur realm, t *testing.T) {
	resetState()
	fundRealm(100_000_000)
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 5_000_000}})
	id := mustPost(cur, t, 5_000_000)

	// Non-poster cannot cancel.
	testing.SetRealm(testing.NewUserRealm(other))
	uassert.Error(t, Cancel(cross(cur), id))
	// Poster cancels and gets the reward back.
	testing.SetRealm(testing.NewUserRealm(poster))
	before := balanceOf(poster)
	uassert.NoError(t, Cancel(cross(cur), id))
	uassert.Equal(t, 5_000_000, int(balanceOf(poster)-before))
	b, _ := GetBounty(id)
	uassert.Equal(t, "Cancelled", b.Status.String())
	uassert.Equal(t, 0, int(GetStats().TotalEscrowed))
}

func TestRelease(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 5_000_000}})
	id := mustPost(cur, t, 5_000_000)
	testing.SetRealm(testing.NewUserRealm(worker))
	uassert.NoError(t, Claim(cross(cur), id))
	// Non-worker cannot release.
	testing.SetRealm(testing.NewUserRealm(other))
	uassert.Error(t, Release(cross(cur), id))
	// Worker releases; bounty re-opens.
	testing.SetRealm(testing.NewUserRealm(worker))
	uassert.NoError(t, Release(cross(cur), id))
	b, _ := GetBounty(id)
	uassert.Equal(t, "Open", b.Status.String())
	// Submitted work cannot be released.
	uassert.NoError(t, Claim(cross(cur), id))
	uassert.NoError(t, SubmitWork(cross(cur), id, "https://github.com/example/pr/1", "Done"))
	uassert.Error(t, Release(cross(cur), id))
}

func TestClaimExpiredRefundsPoster(cur realm, t *testing.T) {
	resetState()
	fundRealm(100_000_000)
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 5_000_000}})
	id := mustPost(cur, t, 5_000_000)

	// Not expired yet.
	uassert.Error(t, ClaimExpired(cross(cur), id))
	// Move the deadline into the past, then settle.
	b, _ := getBounty(id)
	b.ClaimDeadline = nowUnix() - 1
	putBounty(id, b)
	before := balanceOf(poster)
	uassert.NoError(t, ClaimExpired(cross(cur), id))
	uassert.Equal(t, 5_000_000, int(balanceOf(poster)-before))
	b2, _ := GetBounty(id)
	uassert.Equal(t, "Expired", b2.Status.String())
	uassert.Equal(t, 0, int(GetStats().TotalEscrowed))
}

func TestClaimExpiredPaysWorker(cur realm, t *testing.T) {
	resetState()
	fundRealm(100_000_000)
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 5_000_000}})
	id := mustPost(cur, t, 5_000_000)
	testing.SetRealm(testing.NewUserRealm(worker))
	uassert.NoError(t, Claim(cross(cur), id))
	uassert.NoError(t, SubmitWork(cross(cur), id, "https://github.com/example/pr/1", "Done"))
	// Poster silent past the review deadline: worker gets paid.
	b, _ := getBounty(id)
	b.ReviewDeadline = nowUnix() - 1
	putBounty(id, b)
	uassert.NoError(t, ClaimExpired(cross(cur), id))
	uassert.Equal(t, 5_000_000, int(balanceOf(worker)))
	b2, _ := GetBounty(id)
	uassert.Equal(t, "Expired", b2.Status.String())
	uassert.Equal(t, 1, GetStats().TotalPaid)
}

func TestLeaderboardAndRender(cur realm, t *testing.T) {
	resetState()
	fundRealm(100_000_000)
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 5_000_000}})
	id := mustPost(cur, t, 5_000_000)
	testing.SetRealm(testing.NewUserRealm(worker))
	uassert.NoError(t, Claim(cross(cur), id))
	uassert.NoError(t, SubmitWork(cross(cur), id, "https://github.com/example/pr/1", "Done"))
	testing.SetRealm(testing.NewUserRealm(poster))
	uassert.NoError(t, Approve(cross(cur), id))

	rows := Leaderboard(10)
	uassert.Equal(t, 2, len(rows))
	uassert.Equal(t, worker.String(), rows[0].Address)
	uassert.Equal(t, 1, rows[0].Completed)
	uassert.Equal(t, poster.String(), rows[1].Address)

	uassert.True(t, strings.Contains(Render(""), "Questboard"))
	uassert.True(t, strings.Contains(Render("/open"), "No open bounties"))
	uassert.True(t, strings.Contains(Render("/leaderboard"), worker.String()))
	uassert.True(t, strings.Contains(Render("/bounty/b000001"), "Fix the docs"))
	uassert.True(t, strings.Contains(Render("/profile/"+worker.String()), "Completed"))
	uassert.True(t, strings.Contains(Render("/help"), "PostBounty"))
	uassert.True(t, strings.Contains(Render("/nope"), "404"))
	uassert.True(t, strings.Contains(Render("/completed"), "Fix the docs"))
}

func TestGetBountyReturnsCopy(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 5_000_000}})
	id := mustPost(cur, t, 5_000_000)
	b, _ := GetBounty(id)
	b.Title = "HACKED"
	b2, _ := GetBounty(id)
	uassert.Equal(t, "Fix the docs", b2.Title)
}

func TestListOpenLimit(cur realm, t *testing.T) {
	resetState()
	for i := 0; i < 3; i++ {
		testing.SetRealm(testing.NewUserRealm(poster))
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 5_000_000}})
		mustPost(cur, t, 5_000_000)
	}
	uassert.Equal(t, 2, len(ListOpen(2)))
	uassert.Equal(t, 3, len(ListOpen(10)))
}
