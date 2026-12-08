package escrow

import (
	"testing"

	"gno.land/p/nt/uassert/v0"
)

func newBounty() *Bounty {
	return &Bounty{
		ID:             "b000001",
		Poster:         "poster1",
		Title:          "Fix the docs",
		Description:    "Update the README",
		Reward:         5_000_000,
		Status:         StatusOpen,
		CreatedAt:      1000,
		ClaimDeadline:  1000 + 7*86400,
		ReviewDeadline: 1000 + 21*86400,
		Tags:           []string{"docs"},
	}
}

func TestValidateTitle(t *testing.T) {
	uassert.NoError(t, ValidateTitle("abc"))
	uassert.NoError(t, ValidateTitle("A bounty title"))
	uassert.ErrorIs(t, ValidateTitle("ab"), ErrTitleTooShort)
	uassert.ErrorIs(t, ValidateTitle(""), ErrTitleTooShort)
	long := ""
	for i := 0; i < 81; i++ {
		long += "x"
	}
	uassert.ErrorIs(t, ValidateTitle(long), ErrTitleTooShort)
}

func TestValidateDescription(t *testing.T) {
	uassert.NoError(t, ValidateDescription("short"))
	uassert.NoError(t, ValidateDescription(""))
	long := ""
	for i := 0; i < 1001; i++ {
		long += "x"
	}
	uassert.ErrorIs(t, ValidateDescription(long), ErrDescriptionTooLong)
}

func TestValidateReward(t *testing.T) {
	uassert.NoError(t, ValidateReward(1_000_000))
	uassert.NoError(t, ValidateReward(5_000_000))
	uassert.ErrorIs(t, ValidateReward(999_999), ErrRewardTooLow)
	uassert.ErrorIs(t, ValidateReward(0), ErrRewardTooLow)
}

func TestValidateURL(t *testing.T) {
	uassert.NoError(t, ValidateURL("https://github.com/example/pr/1"))
	uassert.ErrorIs(t, ValidateURL("http://github.com/example"), ErrURLNotHTTPS)
	uassert.ErrorIs(t, ValidateURL("ftp://example.com"), ErrURLNotHTTPS)
	long := "https://example.com/"
	for i := 0; i < 200; i++ {
		long += "x"
	}
	uassert.ErrorIs(t, ValidateURL(long), ErrURLTooLong)
}

func TestValidateTags(t *testing.T) {
	uassert.NoError(t, ValidateTags([]string{"docs", "beginner"}))
	uassert.NoError(t, ValidateTags(nil))
	uassert.ErrorIs(t, ValidateTags([]string{"a", "b", "c", "d", "e", "f"}), ErrTooManyTags)
	uassert.ErrorIs(t, ValidateTags([]string{"this-tag-is-way-too-long"}), ErrTagTooLong)
	// Wrong characters must be ErrTagInvalid, not ErrTagTooLong (old bug).
	uassert.ErrorIs(t, ValidateTags([]string{"Bad_Tag!"}), ErrTagInvalid)
	uassert.ErrorIs(t, ValidateTags([]string{"UPPER"}), ErrTagInvalid)
}

func TestValidateDeadlineDays(t *testing.T) {
	uassert.NoError(t, ValidateDeadlineDays(1))
	uassert.NoError(t, ValidateDeadlineDays(365))
	uassert.ErrorIs(t, ValidateDeadlineDays(0), ErrDeadlineTooShort)
	uassert.ErrorIs(t, ValidateDeadlineDays(366), ErrDeadlineTooShort)
}

func TestSanitize(t *testing.T) {
	uassert.Equal(t, "&lt;script&gt;", Sanitize("<script>"))
	uassert.Equal(t, "click here", Sanitize("[click here](https://evil.example)"))
	uassert.Equal(t, "plain text", Sanitize("plain text"))
}

func TestStatusString(t *testing.T) {
	uassert.Equal(t, "Open", StatusOpen.String())
	uassert.Equal(t, "Claimed", StatusClaimed.String())
	uassert.Equal(t, "Submitted", StatusSubmitted.String())
	uassert.Equal(t, "Paid", StatusPaid.String())
	uassert.Equal(t, "Cancelled", StatusCancelled.String())
	uassert.Equal(t, "Expired", StatusExpired.String())
}

func TestClaimFlow(t *testing.T) {
	b := newBounty()
	uassert.NoError(t, TransitionClaim(b, "worker1", 2000))
	uassert.Equal(t, int(StatusClaimed), int(b.Status))
	uassert.Equal(t, "worker1", b.Worker)
	// Poster cannot claim their own bounty.
	b2 := newBounty()
	uassert.ErrorIs(t, TransitionClaim(b2, "poster1", 2000), ErrSelfClaim)
	// Already claimed: second claim fails.
	uassert.ErrorIs(t, TransitionClaim(b, "worker2", 2000), ErrInvalidStatus)
}

func TestClaimDeadlineExpired(t *testing.T) {
	b := newBounty()
	// Past the claim deadline the error must be ErrDeadlineExpired,
	// not ErrTitleTooShort (old bug).
	err := TransitionClaim(b, "worker1", b.ClaimDeadline+1)
	uassert.ErrorIs(t, err, ErrDeadlineExpired)
	uassert.Equal(t, int(StatusOpen), int(b.Status))
}

func TestSubmitFlow(t *testing.T) {
	b := newBounty()
	uassert.NoError(t, TransitionClaim(b, "worker1", 2000))
	uassert.NoError(t, TransitionSubmit(b, "worker1", "https://github.com/example/pr/1", "Done", 3000))
	uassert.Equal(t, int(StatusSubmitted), int(b.Status))
	uassert.Equal(t, "https://github.com/example/pr/1", b.SubmissionURL)
	// Only the worker can submit.
	b2 := newBounty()
	uassert.NoError(t, TransitionClaim(b2, "worker1", 2000))
	uassert.ErrorIs(t, TransitionSubmit(b2, "worker2", "https://github.com/example/pr/1", "Done", 3000), ErrNotWorker)
	// Non-https submission is rejected.
	b3 := newBounty()
	uassert.NoError(t, TransitionClaim(b3, "worker1", 2000))
	uassert.ErrorIs(t, TransitionSubmit(b3, "worker1", "http://example.com", "Done", 3000), ErrURLNotHTTPS)
}

func TestApproveFlow(t *testing.T) {
	b := newBounty()
	uassert.NoError(t, TransitionClaim(b, "worker1", 2000))
	uassert.NoError(t, TransitionSubmit(b, "worker1", "https://github.com/example/pr/1", "Done", 3000))
	uassert.NoError(t, TransitionApprove(b, "poster1"))
	uassert.Equal(t, int(StatusPaid), int(b.Status))
	// Only the poster can approve.
	b2 := newBounty()
	uassert.NoError(t, TransitionClaim(b2, "worker1", 2000))
	uassert.NoError(t, TransitionSubmit(b2, "worker1", "https://github.com/example/pr/1", "Done", 3000))
	uassert.ErrorIs(t, TransitionApprove(b2, "worker1"), ErrUnauthorized)
	// Cannot approve an Open bounty.
	uassert.ErrorIs(t, TransitionApprove(newBounty(), "poster1"), ErrInvalidStatus)
}

func TestRejectFlow(t *testing.T) {
	b := newBounty()
	uassert.NoError(t, TransitionClaim(b, "worker1", 2000))
	uassert.NoError(t, TransitionSubmit(b, "worker1", "https://github.com/example/pr/1", "Done", 3000))
	// 1st rejection: back to Claimed, worker retries, reason recorded.
	uassert.NoError(t, TransitionReject(b, "poster1", "needs more tests"))
	uassert.Equal(t, int(StatusClaimed), int(b.Status))
	uassert.Equal(t, 1, b.RejectionCount)
	uassert.Equal(t, "needs more tests", b.RejectionReason)
	uassert.Equal(t, "", b.SubmissionURL)
	// 2nd rejection: worker is released, bounty re-opens.
	uassert.NoError(t, TransitionSubmit(b, "worker1", "https://github.com/example/pr/2", "Fixed", 4000))
	uassert.NoError(t, TransitionReject(b, "poster1", "still not right"))
	uassert.Equal(t, int(StatusOpen), int(b.Status))
	uassert.Equal(t, 2, b.RejectionCount)
	uassert.Equal(t, "", b.Worker)
	// Only the poster can reject.
	b2 := newBounty()
	uassert.NoError(t, TransitionClaim(b2, "worker1", 2000))
	uassert.NoError(t, TransitionSubmit(b2, "worker1", "https://github.com/example/pr/1", "Done", 3000))
	uassert.ErrorIs(t, TransitionReject(b2, "worker1", "no"), ErrUnauthorized)
}

func TestCancelFlow(t *testing.T) {
	b := newBounty()
	uassert.NoError(t, TransitionCancel(b, "poster1"))
	uassert.Equal(t, int(StatusCancelled), int(b.Status))
	// Only the poster can cancel, and only while Open.
	b2 := newBounty()
	uassert.ErrorIs(t, TransitionCancel(b2, "worker1"), ErrUnauthorized)
	uassert.NoError(t, TransitionClaim(b2, "worker1", 2000))
	uassert.ErrorIs(t, TransitionCancel(b2, "poster1"), ErrInvalidStatus)
}

func TestExpireFlow(t *testing.T) {
	// Open bounty past its claim deadline expires.
	b := newBounty()
	uassert.True(t, CanExpire(b, b.ClaimDeadline+1))
	uassert.NoError(t, TransitionExpire(b, b.ClaimDeadline+1))
	uassert.Equal(t, int(StatusExpired), int(b.Status))
	// Claimed bounty past its claim deadline expires.
	b2 := newBounty()
	uassert.NoError(t, TransitionClaim(b2, "worker1", 2000))
	uassert.True(t, CanExpire(b2, b2.ClaimDeadline+1))
	// Submitted bounty past its review deadline expires.
	b3 := newBounty()
	uassert.NoError(t, TransitionClaim(b3, "worker1", 2000))
	uassert.NoError(t, TransitionSubmit(b3, "worker1", "https://github.com/example/pr/1", "Done", 3000))
	uassert.False(t, CanExpire(b3, b3.ReviewDeadline-1))
	uassert.True(t, CanExpire(b3, b3.ReviewDeadline+1))
	// A Paid bounty never expires.
	b4 := newBounty()
	uassert.NoError(t, TransitionClaim(b4, "worker1", 2000))
	uassert.NoError(t, TransitionSubmit(b4, "worker1", "https://github.com/example/pr/1", "Done", 3000))
	uassert.NoError(t, TransitionApprove(b4, "poster1"))
	uassert.False(t, CanExpire(b4, b4.ReviewDeadline+1000000))
	uassert.ErrorIs(t, TransitionExpire(b4, b4.ReviewDeadline+1000000), ErrInvalidStatus)
}
