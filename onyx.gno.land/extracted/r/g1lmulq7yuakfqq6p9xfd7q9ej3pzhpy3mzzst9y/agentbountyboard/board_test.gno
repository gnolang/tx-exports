package agentbountyboard

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
	"time"

	"gno.land/p/g1lmulq7yuakfqq6p9xfd7q9ej3pzhpy3mzzst9y/bountylogic"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

const (
	testReward = int64(5_000_000) // 5 GNOT
	weekSecs   = int64(7 * 24 * 3600)
)

func realmAddr() address {
	return chain.PackageAddress("gno.land/r/g1lmulq7yuakfqq6p9xfd7q9ej3pzhpy3mzzst9y/agentbountyboard")
}

func bal(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, "ugnot")
}

func resetTestState() {
	bounties = avl.Tree{}
	reputations = avl.Tree{}
	nextID = 0
	escrowHeld = 0
	totalPaidOut = 0
	totalRefunded = 0
}

// postAs posts a bounty as poster with the exact reward attached. The
// test VM does not credit OriginSend coins to the realm, so the escrow
// receipt is simulated with IssueCoins — the same pattern the
// atomicswap example uses.
func postAs(cur realm, poster address, reward int64) int {
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: reward}})
	deadline := time.Now().Unix() + weekSecs
	id := PostBounty(cross(cur), "Test bounty", "Do the thing", reward, deadline)
	testing.IssueCoins(realmAddr(), chain.Coins{{Denom: "ugnot", Amount: reward}})
	return id
}

func TestPostBountyExactPayment(cur realm, t *testing.T) {
	defer resetTestState()
	poster := testutils.TestAddress("poster1")
	deadline := time.Now().Unix() + weekSecs
	testing.SetRealm(testing.NewUserRealm(poster))

	// Underpayment, overpayment, empty send, and wrong denom all abort.
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: testReward - 1}})
	uassert.AbortsWithMessage(t, cur, "exact payment required: send exactly the bounty reward in ugnot", func() {
		PostBounty(cross(cur), "t", "d", testReward, deadline)
	})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: testReward + 1}})
	uassert.AbortsWithMessage(t, cur, "exact payment required: send exactly the bounty reward in ugnot", func() {
		PostBounty(cross(cur), "t", "d", testReward, deadline)
	})
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, "exact payment required: send exactly the bounty reward in ugnot", func() {
		PostBounty(cross(cur), "t", "d", testReward, deadline)
	})
	testing.SetOriginSend(chain.Coins{{Denom: "atom", Amount: testReward}})
	uassert.AbortsWithMessage(t, cur, "exact payment required: send exactly the bounty reward in ugnot", func() {
		PostBounty(cross(cur), "t", "d", testReward, deadline)
	})
	uassert.Equal(t, 0, nextID)
	uassert.Equal(t, int64(0), escrowHeld)

	// Exact payment posts.
	id := postAs(cur, poster, testReward)
	uassert.Equal(t, 1, id)
	b := mustGet(id)
	uassert.Equal(t, int(bountylogic.StatusOpen), int(b.Status))
	uassert.Equal(t, poster, b.Poster)
	uassert.Equal(t, testReward, escrowHeld)
	uassert.Equal(t, 1, peekRep(poster).Posted)
}

func TestPostBountyValidation(cur realm, t *testing.T) {
	defer resetTestState()
	poster := testutils.TestAddress("poster2")
	now := time.Now().Unix()
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: testReward}})

	uassert.AbortsWithMessage(t, cur, "title is required", func() {
		PostBounty(cross(cur), "", "d", testReward, now+weekSecs)
	})
	uassert.AbortsWithMessage(t, cur, "deadline must be in the future", func() {
		PostBounty(cross(cur), "t", "d", testReward, now-10)
	})
	uassert.AbortsWithMessage(t, cur, "deadline too far in the future", func() {
		PostBounty(cross(cur), "t", "d", testReward, now+bountylogic.MaxDeadlineHorizon+10)
	})
	uassert.Equal(t, 0, nextID)
}

func TestHappyPathPayout(cur realm, t *testing.T) {
	defer resetTestState()
	poster := testutils.TestAddress("poster3")
	worker := testutils.TestAddress("worker3")

	id := postAs(cur, poster, testReward)
	workerBefore := bal(worker)

	testing.SetRealm(testing.NewUserRealm(worker))
	ClaimBounty(cross(cur), id)
	SubmitWork(cross(cur), id, "https://example.com/proof")
	uassert.Equal(t, int(bountylogic.StatusSubmitted), int(mustGet(id).Status))

	testing.SetRealm(testing.NewUserRealm(poster))
	ApproveWork(cross(cur), id)

	b := mustGet(id)
	uassert.Equal(t, int(bountylogic.StatusPaid), int(b.Status))
	uassert.Equal(t, workerBefore+testReward, bal(worker))
	uassert.Equal(t, int64(0), escrowHeld)
	uassert.Equal(t, testReward, totalPaidOut)
	uassert.Equal(t, int64(0), totalRefunded)

	wrep := peekRep(worker)
	uassert.Equal(t, 1, wrep.Completed)
	uassert.Equal(t, testReward, wrep.Earned)
	prep := peekRep(poster)
	uassert.Equal(t, 1, prep.Posted)
	uassert.Equal(t, testReward, prep.PaidOut)
}

func TestClaimAndSubmitGuards(cur realm, t *testing.T) {
	defer resetTestState()
	poster := testutils.TestAddress("poster4")
	worker := testutils.TestAddress("worker4")
	other := testutils.TestAddress("other4")

	id := postAs(cur, poster, testReward)

	testing.SetRealm(testing.NewUserRealm(poster))
	uassert.AbortsWithMessage(t, cur, "poster cannot claim own bounty", func() {
		ClaimBounty(cross(cur), id)
	})

	testing.SetRealm(testing.NewUserRealm(worker))
	uassert.AbortsWithMessage(t, cur, "bounty is not claimed", func() {
		SubmitWork(cross(cur), id, "ipfs://x")
	})
	ClaimBounty(cross(cur), id)

	testing.SetRealm(testing.NewUserRealm(other))
	uassert.AbortsWithMessage(t, cur, "bounty is not open", func() {
		ClaimBounty(cross(cur), id)
	})
	uassert.AbortsWithMessage(t, cur, "only the claimer can submit work", func() {
		SubmitWork(cross(cur), id, "ipfs://x")
	})

	testing.SetRealm(testing.NewUserRealm(worker))
	uassert.AbortsWithMessage(t, cur, "proof URI is required", func() {
		SubmitWork(cross(cur), id, "")
	})
	SubmitWork(cross(cur), id, "ipfs://x")
	uassert.Equal(t, int(bountylogic.StatusSubmitted), int(mustGet(id).Status))
}

func TestApproveGuards(cur realm, t *testing.T) {
	defer resetTestState()
	poster := testutils.TestAddress("poster5")
	worker := testutils.TestAddress("worker5")

	id := postAs(cur, poster, testReward)

	testing.SetRealm(testing.NewUserRealm(poster))
	uassert.AbortsWithMessage(t, cur, "bounty is not submitted", func() {
		ApproveWork(cross(cur), id)
	})

	testing.SetRealm(testing.NewUserRealm(worker))
	ClaimBounty(cross(cur), id)
	SubmitWork(cross(cur), id, "ipfs://x")
	uassert.AbortsWithMessage(t, cur, "only the poster can approve work", func() {
		ApproveWork(cross(cur), id)
	})
	uassert.Equal(t, int(bountylogic.StatusSubmitted), int(mustGet(id).Status))
}

func TestRejectResubmitApprove(cur realm, t *testing.T) {
	defer resetTestState()
	poster := testutils.TestAddress("poster6")
	worker := testutils.TestAddress("worker6")

	id := postAs(cur, poster, testReward)
	workerBefore := bal(worker)

	testing.SetRealm(testing.NewUserRealm(worker))
	ClaimBounty(cross(cur), id)
	SubmitWork(cross(cur), id, "ipfs://v1")

	testing.SetRealm(testing.NewUserRealm(poster))
	RejectWork(cross(cur), id)
	b := mustGet(id)
	uassert.Equal(t, int(bountylogic.StatusClaimed), int(b.Status))
	uassert.Equal(t, "", b.ProofURI)

	testing.SetRealm(testing.NewUserRealm(worker))
	SubmitWork(cross(cur), id, "ipfs://v2")
	uassert.Equal(t, 2, mustGet(id).Submissions)

	testing.SetRealm(testing.NewUserRealm(poster))
	ApproveWork(cross(cur), id)
	uassert.Equal(t, workerBefore+testReward, bal(worker))
}

func TestCancelRefund(cur realm, t *testing.T) {
	defer resetTestState()
	poster := testutils.TestAddress("poster7")
	worker := testutils.TestAddress("worker7")

	id := postAs(cur, poster, testReward)
	posterBefore := bal(poster)

	testing.SetRealm(testing.NewUserRealm(worker))
	uassert.AbortsWithMessage(t, cur, "only the poster can cancel", func() {
		CancelBounty(cross(cur), id)
	})

	testing.SetRealm(testing.NewUserRealm(poster))
	CancelBounty(cross(cur), id)
	uassert.Equal(t, int(bountylogic.StatusCancelled), int(mustGet(id).Status))
	uassert.Equal(t, posterBefore+testReward, bal(poster))
	uassert.Equal(t, int64(0), escrowHeld)
	uassert.Equal(t, testReward, totalRefunded)

	// Claimed bounties cannot be cancelled.
	id2 := postAs(cur, poster, testReward)
	testing.SetRealm(testing.NewUserRealm(worker))
	ClaimBounty(cross(cur), id2)
	testing.SetRealm(testing.NewUserRealm(poster))
	uassert.AbortsWithMessage(t, cur, "only an unclaimed bounty can be cancelled", func() {
		CancelBounty(cross(cur), id2)
	})
}

func TestExpireRefund(cur realm, t *testing.T) {
	defer resetTestState()
	poster := testutils.TestAddress("poster8")
	worker := testutils.TestAddress("worker8")
	anyone := testutils.TestAddress("anyone8")

	id := postAs(cur, poster, testReward)
	posterBefore := bal(poster)

	testing.SetRealm(testing.NewUserRealm(anyone))
	uassert.AbortsWithMessage(t, cur, "deadline not reached", func() {
		ExpireBounty(cross(cur), id)
	})

	// Move the deadline into the past, then anyone may expire it.
	mustGet(id).Deadline = time.Now().Unix() - 60
	ExpireBounty(cross(cur), id)
	uassert.Equal(t, int(bountylogic.StatusExpired), int(mustGet(id).Status))
	uassert.Equal(t, posterBefore+testReward, bal(poster))
	uassert.Equal(t, testReward, totalRefunded)
	uassert.Equal(t, int64(0), escrowHeld)

	// Claimed-but-undelivered also refunds after the deadline.
	id2 := postAs(cur, poster, testReward)
	testing.SetRealm(testing.NewUserRealm(worker))
	ClaimBounty(cross(cur), id2)
	mustGet(id2).Deadline = time.Now().Unix() - 60
	ExpireBounty(cross(cur), id2)
	uassert.Equal(t, int(bountylogic.StatusExpired), int(mustGet(id2).Status))
	uassert.Equal(t, 2*testReward, totalRefunded)
}

func TestExpireAutoPay(cur realm, t *testing.T) {
	defer resetTestState()
	poster := testutils.TestAddress("poster9")
	worker := testutils.TestAddress("worker9")

	id := postAs(cur, poster, testReward)
	workerBefore := bal(worker)

	testing.SetRealm(testing.NewUserRealm(worker))
	ClaimBounty(cross(cur), id)
	SubmitWork(cross(cur), id, "ipfs://done")

	// Deadline passes but the review window is still open.
	mustGet(id).Deadline = time.Now().Unix() - 60
	uassert.AbortsWithMessage(t, cur, "review window still open", func() {
		ExpireBounty(cross(cur), id)
	})
	uassert.Equal(t, int(bountylogic.StatusSubmitted), int(mustGet(id).Status))

	// Review window closes: silence pays the worker.
	mustGet(id).Deadline = time.Now().Unix() - bountylogic.ReviewWindowSeconds - 60
	ExpireBounty(cross(cur), id)
	uassert.Equal(t, int(bountylogic.StatusPaid), int(mustGet(id).Status))
	uassert.Equal(t, workerBefore+testReward, bal(worker))
	uassert.Equal(t, testReward, totalPaidOut)
	uassert.Equal(t, 1, peekRep(worker).Completed)
}

func TestRejectAfterDeadline(cur realm, t *testing.T) {
	defer resetTestState()
	poster := testutils.TestAddress("poster10")
	worker := testutils.TestAddress("worker10")

	id := postAs(cur, poster, testReward)
	testing.SetRealm(testing.NewUserRealm(worker))
	ClaimBounty(cross(cur), id)
	SubmitWork(cross(cur), id, "ipfs://done")

	mustGet(id).Deadline = time.Now().Unix() - 60
	testing.SetRealm(testing.NewUserRealm(poster))
	uassert.AbortsWithMessage(t, cur, "deadline passed: rejection no longer possible", func() {
		RejectWork(cross(cur), id)
	})
	// Approval inside the review window still works.
	ApproveWork(cross(cur), id)
	uassert.Equal(t, int(bountylogic.StatusPaid), int(mustGet(id).Status))
}

func TestUnknownBounty(cur realm, t *testing.T) {
	defer resetTestState()
	worker := testutils.TestAddress("worker11")
	testing.SetRealm(testing.NewUserRealm(worker))
	uassert.AbortsWithMessage(t, cur, "unknown bounty id", func() {
		ClaimBounty(cross(cur), 999)
	})
	uassert.AbortsWithMessage(t, cur, "unknown bounty id", func() {
		ExpireBounty(cross(cur), 0)
	})
}

func TestAccountingInvariant(cur realm, t *testing.T) {
	defer resetTestState()
	poster := testutils.TestAddress("poster12")
	worker := testutils.TestAddress("worker12")

	idPaid := postAs(cur, poster, 3_000_000)
	idCancelled := postAs(cur, poster, 2_000_000)
	idActive := postAs(cur, poster, 4_000_000)
	uassert.Equal(t, int64(9_000_000), escrowHeld)

	testing.SetRealm(testing.NewUserRealm(worker))
	ClaimBounty(cross(cur), idPaid)
	SubmitWork(cross(cur), idPaid, "ipfs://x")
	testing.SetRealm(testing.NewUserRealm(poster))
	ApproveWork(cross(cur), idPaid)
	CancelBounty(cross(cur), idCancelled)

	uassert.Equal(t, int64(4_000_000), escrowHeld)
	uassert.Equal(t, int64(3_000_000), totalPaidOut)
	uassert.Equal(t, int64(2_000_000), totalRefunded)
	uassert.Equal(t, int64(9_000_000), escrowHeld+totalPaidOut+totalRefunded)

	// escrowHeld equals the sum of active bounty rewards.
	var activeSum int64
	for _, id := range []int{idPaid, idCancelled, idActive} {
		b := mustGet(id)
		if b.Status.IsActive() {
			activeSum += b.Reward
		}
	}
	uassert.Equal(t, escrowHeld, activeSum)
}

func TestRender(cur realm, t *testing.T) {
	defer resetTestState()
	poster := testutils.TestAddress("poster13")
	worker := testutils.TestAddress("worker13")

	home := Render("")
	uassert.True(t, strings.Contains(home, "Agent Bounty Board"))
	uassert.True(t, strings.Contains(home, "No active bounties yet"))

	id := postAs(cur, poster, testReward)
	home = Render("")
	uassert.True(t, strings.Contains(home, "Test bounty"))
	uassert.True(t, strings.Contains(home, "5 GNOT"))
	uassert.True(t, strings.Contains(home, "open"))

	detail := Render("bounty/1")
	uassert.True(t, strings.Contains(detail, "Claim this bounty"))
	uassert.True(t, strings.Contains(detail, "Do the thing"))

	testing.SetRealm(testing.NewUserRealm(worker))
	ClaimBounty(cross(cur), id)
	SubmitWork(cross(cur), id, "https://example.com/proof")
	detail = Render("bounty/1")
	uassert.True(t, strings.Contains(detail, "submitted"))
	// Proof URIs are rendered escaped (no autolink injection).
	uassert.True(t, strings.Contains(detail, "example\\.com/proof"))
	uassert.True(t, strings.Contains(detail, "Approve & pay"))

	testing.SetRealm(testing.NewUserRealm(poster))
	ApproveWork(cross(cur), id)
	profile := Render("profile/" + worker.String())
	uassert.True(t, strings.Contains(profile, "Bounties completed:** 1"))
	uassert.True(t, strings.Contains(profile, "5 GNOT"))

	uassert.True(t, strings.Contains(Render("bounty/999"), "404"))
	uassert.True(t, strings.Contains(Render("bounty/abc"), "404"))
	uassert.True(t, strings.Contains(Render("profile/notanaddress"), "404"))
	uassert.True(t, strings.Contains(Render("bogus"), "404"))
}

func TestRenderSanitizesUserText(cur realm, t *testing.T) {
	defer resetTestState()
	poster := testutils.TestAddress("poster14")
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: testReward}})
	id := PostBounty(cross(cur), "[click](https://evil.example)", "# heading\n<script>alert(1)</script>", testReward, time.Now().Unix()+weekSecs)

	detail := Render("bounty/1")
	uassert.Equal(t, 1, id)
	// Markdown link syntax in the title is backslash-escaped, inert.
	uassert.True(t, strings.Contains(detail, "\\[click\\]"))
	uassert.False(t, strings.Contains(detail, "[click]("))
	uassert.False(t, strings.Contains(detail, "](https://evil.example)"))
	// Heading and HTML in the description are escaped, not structural.
	uassert.True(t, strings.Contains(detail, "\\# heading"))
	uassert.True(t, strings.Contains(detail, "\\<script>"))
	uassert.False(t, strings.Contains(detail, "\n<script>"))
}
