package bountylogic

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

const (
	testNow      = int64(1_700_000_000)
	testDeadline = testNow + 7*24*3600
	testReward   = int64(5_000_000) // 5 GNOT
)

func newTestBounty() (*Bounty, address, address) {
	poster := testutils.TestAddress("poster")
	worker := testutils.TestAddress("worker")
	b := &Bounty{
		ID:        1,
		Poster:    poster,
		Title:     "Write a haiku about gnomes",
		Reward:    testReward,
		Deadline:  testDeadline,
		CreatedAt: testNow,
		Status:    StatusOpen,
	}
	return b, poster, worker
}

func TestValidateNew(t *testing.T) {
	uassert.Equal(t, "", ValidateNew("ok title", "desc", 1, testDeadline, testNow))
	uassert.Equal(t, "title is required", ValidateNew("", "desc", 1, testDeadline, testNow))
	uassert.Equal(t, "title too long", ValidateNew(longString(MaxTitleLen+1), "desc", 1, testDeadline, testNow))
	uassert.Equal(t, "description too long", ValidateNew("t", longString(MaxDescriptionLen+1), 1, testDeadline, testNow))
	uassert.Equal(t, "reward must be positive", ValidateNew("t", "d", 0, testDeadline, testNow))
	uassert.Equal(t, "reward must be positive", ValidateNew("t", "d", -5, testDeadline, testNow))
	uassert.Equal(t, "reward exceeds maximum", ValidateNew("t", "d", MaxRewardUgnot+1, testDeadline, testNow))
	uassert.Equal(t, "", ValidateNew("t", "d", MaxRewardUgnot, testDeadline, testNow))
	uassert.Equal(t, "deadline must be in the future", ValidateNew("t", "d", 1, testNow, testNow))
	uassert.Equal(t, "deadline must be in the future", ValidateNew("t", "d", 1, testNow-1, testNow))
	uassert.Equal(t, "deadline too far in the future", ValidateNew("t", "d", 1, testNow+MaxDeadlineHorizon+1, testNow))
	uassert.Equal(t, "", ValidateNew("t", "d", 1, testNow+MaxDeadlineHorizon, testNow))
}

func TestHappyPath(t *testing.T) {
	b, poster, worker := newTestBounty()

	uassert.Equal(t, "", b.Claim(worker, testNow+60))
	uassert.Equal(t, int(StatusClaimed), int(b.Status))
	uassert.Equal(t, worker, b.Claimer)

	uassert.Equal(t, "", b.Submit(worker, "https://example.com/proof", testNow+3600))
	uassert.Equal(t, int(StatusSubmitted), int(b.Status))
	uassert.Equal(t, 1, b.Submissions)
	uassert.Equal(t, "https://example.com/proof", b.ProofURI)

	uassert.Equal(t, "", b.Approve(poster))
	uassert.Equal(t, int(StatusPaid), int(b.Status))
	uassert.True(t, b.Status.IsFinal())
}

func TestClaimGuards(t *testing.T) {
	b, poster, worker := newTestBounty()
	other := testutils.TestAddress("other")

	uassert.Equal(t, "poster cannot claim own bounty", b.Claim(poster, testNow+60))
	uassert.Equal(t, int(StatusOpen), int(b.Status))

	uassert.Equal(t, "claim deadline passed", b.Claim(worker, testDeadline))
	uassert.Equal(t, "claim deadline passed", b.Claim(worker, testDeadline+1))

	uassert.Equal(t, "", b.Claim(worker, testNow+60))
	uassert.Equal(t, "bounty is not open", b.Claim(other, testNow+120))
	uassert.Equal(t, worker, b.Claimer)
}

func TestSubmitGuards(t *testing.T) {
	b, _, worker := newTestBounty()
	other := testutils.TestAddress("other")

	uassert.Equal(t, "bounty is not claimed", b.Submit(worker, "ipfs://x", testNow+60))

	uassert.Equal(t, "", b.Claim(worker, testNow+60))
	uassert.Equal(t, "only the claimer can submit work", b.Submit(other, "ipfs://x", testNow+120))
	uassert.Equal(t, "proof URI is required", b.Submit(worker, "", testNow+120))
	uassert.Equal(t, "proof URI too long", b.Submit(worker, longString(MaxProofURILen+1), testNow+120))
	uassert.Equal(t, "submission deadline passed", b.Submit(worker, "ipfs://x", testDeadline))
	uassert.Equal(t, int(StatusClaimed), int(b.Status))
	uassert.Equal(t, 0, b.Submissions)
}

func TestApproveGuards(t *testing.T) {
	b, poster, worker := newTestBounty()

	uassert.Equal(t, "bounty is not submitted", b.Approve(poster))
	uassert.Equal(t, "", b.Claim(worker, testNow+60))
	uassert.Equal(t, "bounty is not submitted", b.Approve(poster))
	uassert.Equal(t, "", b.Submit(worker, "ipfs://x", testNow+120))

	uassert.Equal(t, "only the poster can approve work", b.Approve(worker))
	uassert.Equal(t, int(StatusSubmitted), int(b.Status))

	uassert.Equal(t, "", b.Approve(poster))
	uassert.Equal(t, "bounty is not submitted", b.Approve(poster))
}

func TestRejectAndResubmit(t *testing.T) {
	b, poster, worker := newTestBounty()

	uassert.Equal(t, "", b.Claim(worker, testNow+60))
	uassert.Equal(t, "", b.Submit(worker, "ipfs://v1", testNow+120))

	uassert.Equal(t, "only the poster can reject work", b.Reject(worker, testNow+180))
	uassert.Equal(t, "", b.Reject(poster, testNow+180))
	uassert.Equal(t, int(StatusClaimed), int(b.Status))
	uassert.Equal(t, "", b.ProofURI)

	// Resubmission after rejection works and counts both submissions.
	uassert.Equal(t, "", b.Submit(worker, "ipfs://v2", testNow+240))
	uassert.Equal(t, 2, b.Submissions)
	uassert.Equal(t, "ipfs://v2", b.ProofURI)

	// Rejection after the deadline is no longer possible.
	uassert.Equal(t, "deadline passed: rejection no longer possible", b.Reject(poster, testDeadline))
	uassert.Equal(t, int(StatusSubmitted), int(b.Status))

	// But approval during the review window still works.
	uassert.Equal(t, "", b.Approve(poster))
	uassert.Equal(t, int(StatusPaid), int(b.Status))
}

func TestCancel(t *testing.T) {
	b, poster, worker := newTestBounty()

	uassert.Equal(t, "only the poster can cancel", b.Cancel(worker))
	uassert.Equal(t, "", b.Cancel(poster))
	uassert.Equal(t, int(StatusCancelled), int(b.Status))

	b2, poster2, worker2 := newTestBounty()
	uassert.Equal(t, "", b2.Claim(worker2, testNow+60))
	uassert.Equal(t, "only an unclaimed bounty can be cancelled", b2.Cancel(poster2))
	uassert.Equal(t, int(StatusClaimed), int(b2.Status))
}

func TestExpireRefund(t *testing.T) {
	b, _, worker := newTestBounty()

	action, err := b.Expire(testDeadline)
	uassert.Equal(t, "", action)
	uassert.Equal(t, "deadline not reached", err)

	action, err = b.Expire(testDeadline + 1)
	uassert.Equal(t, "refund", action)
	uassert.Equal(t, "", err)
	uassert.Equal(t, int(StatusExpired), int(b.Status))

	// Claimed but never submitted: also refunds.
	b2, _, _ := newTestBounty()
	uassert.Equal(t, "", b2.Claim(worker, testNow+60))
	action, err = b2.Expire(testDeadline + 3600)
	uassert.Equal(t, "refund", action)
	uassert.Equal(t, "", err)
	uassert.Equal(t, int(StatusExpired), int(b2.Status))

	// Final bounties cannot expire again.
	action, err = b2.Expire(testDeadline + 7200)
	uassert.Equal(t, "", action)
	uassert.Equal(t, "bounty is already final", err)
}

func TestExpireAutoPay(t *testing.T) {
	b, _, worker := newTestBounty()
	uassert.Equal(t, "", b.Claim(worker, testNow+60))
	uassert.Equal(t, "", b.Submit(worker, "ipfs://x", testNow+120))

	// Inside the review window, expiry is refused.
	action, err := b.Expire(testDeadline + ReviewWindowSeconds)
	uassert.Equal(t, "", action)
	uassert.Equal(t, "review window still open", err)
	uassert.Equal(t, int(StatusSubmitted), int(b.Status))

	// Once the window closes, silence pays the worker.
	action, err = b.Expire(testDeadline + ReviewWindowSeconds + 1)
	uassert.Equal(t, "pay", action)
	uassert.Equal(t, "", err)
	uassert.Equal(t, int(StatusPaid), int(b.Status))
}

func TestReputation(t *testing.T) {
	var r Reputation
	r.OnPost()
	r.OnPost()
	r.OnPaidAsWorker(5_000_000)
	r.OnPaidAsWorker(2_500_000)
	r.OnPaidAsPoster(5_000_000)
	uassert.Equal(t, 2, r.Posted)
	uassert.Equal(t, 2, r.Completed)
	uassert.Equal(t, int64(7_500_000), r.Earned)
	uassert.Equal(t, int64(5_000_000), r.PaidOut)
}

func TestFormatGNOT(t *testing.T) {
	uassert.Equal(t, "0 GNOT", FormatGNOT(0))
	uassert.Equal(t, "0.000001 GNOT", FormatGNOT(1))
	uassert.Equal(t, "1 GNOT", FormatGNOT(1_000_000))
	uassert.Equal(t, "1.5 GNOT", FormatGNOT(1_500_000))
	uassert.Equal(t, "12.345678 GNOT", FormatGNOT(12_345_678))
	uassert.Equal(t, "1000000 GNOT", FormatGNOT(1_000_000_000_000))
	uassert.Equal(t, "0.1 GNOT", FormatGNOT(100_000))
}

func TestRemaining(t *testing.T) {
	uassert.Equal(t, "deadline passed", Remaining(testNow, testNow))
	uassert.Equal(t, "deadline passed", Remaining(testNow-60, testNow))
	uassert.Equal(t, "9m left", Remaining(testNow+9*60, testNow))
	uassert.Equal(t, "5h 12m left", Remaining(testNow+5*3600+12*60, testNow))
	uassert.Equal(t, "3d 4h left", Remaining(testNow+3*86400+4*3600, testNow))
}

func TestStatusLabels(t *testing.T) {
	uassert.Equal(t, "open", StatusOpen.String())
	uassert.Equal(t, "claimed", StatusClaimed.String())
	uassert.Equal(t, "submitted", StatusSubmitted.String())
	uassert.Equal(t, "paid", StatusPaid.String())
	uassert.Equal(t, "cancelled", StatusCancelled.String())
	uassert.Equal(t, "expired", StatusExpired.String())
	uassert.True(t, StatusOpen.IsActive())
	uassert.True(t, StatusSubmitted.IsActive())
	uassert.False(t, StatusPaid.IsActive())
	uassert.True(t, StatusExpired.IsFinal())
}

func longString(n int) string {
	s := ""
	for i := 0; i < n; i++ {
		s += "x"
	}
	return s
}
