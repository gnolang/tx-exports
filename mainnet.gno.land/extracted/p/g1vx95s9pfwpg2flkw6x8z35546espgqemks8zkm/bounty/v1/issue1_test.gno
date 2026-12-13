package bounty

// Regression tests for the findings in
// https://github.com/ElTanque81/barkeep/issues/1 (reported by Makabeez).
// Each test mirrors one PoC from the report and asserts the v1 behaviour.

import (
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

var (
	squat  = testutils.TestAddress("squat")
	honest = testutils.TestAddress("honest")
)

// Finding 1: a rejected hunter could re-claim forever and the poster could not
// get out while the bounty was claimed.
func TestIssue1_RejectedHunterCannotReclaim(t *testing.T) {
	bd := NewBoard(Config{})
	b, err := bd.Post(poster, "Task", "", 5_000_000, 30*24*time.Hour, 72*time.Hour, t0)
	urequire.NoError(t, err)

	_, err = bd.Claim(b.ID, squat, t0)
	urequire.NoError(t, err)
	_, err = bd.Submit(b.ID, squat, "junk", t0.Add(time.Hour))
	urequire.NoError(t, err)
	_, err = bd.Reject(b.ID, poster, "junk", t0.Add(2*time.Hour))
	urequire.NoError(t, err)

	_, err = bd.Claim(b.ID, squat, t0.Add(3*time.Hour))
	uassert.ErrorIs(t, err, ErrBarred)
	uassert.True(t, b.IsBarred(squat))

	_, err = bd.Claim(b.ID, honest, t0.Add(3*time.Hour))
	urequire.NoError(t, err)
	uassert.Equal(t, honest, b.Hunter)
}

func TestIssue1_PosterCanCancelClaimedWithoutSubmission(t *testing.T) {
	bd := NewBoard(Config{})
	b, _ := bd.Post(poster, "Task", "", 5_000_000, 30*24*time.Hour, 72*time.Hour, t0)
	bd.Claim(b.ID, squat, t0)

	_, err := bd.Cancel(b.ID, squat, t0)
	uassert.ErrorIs(t, err, ErrNotPoster)

	_, err = bd.Cancel(b.ID, poster, t0.Add(time.Hour))
	urequire.NoError(t, err)
	uassert.True(t, b.Status == StatusCancelled)
	uassert.Equal(t, address(""), b.Hunter)
	uassert.Equal(t, int64(0), bd.Escrowed())

	s := bd.Stats(poster)
	uassert.Equal(t, 1, s.Cancelled)
	uassert.Equal(t, 1, s.CancelledClaims)
}

func TestIssue1_NoCancelWithPendingSubmission(t *testing.T) {
	bd := NewBoard(Config{})
	b, _ := bd.Post(poster, "Task", "", 5_000_000, 24*time.Hour, 72*time.Hour, t0)
	bd.Claim(b.ID, honest, t0)
	bd.Submit(b.ID, honest, "https://example.com/pr/1", t0)

	_, err := bd.Cancel(b.ID, poster, t0.Add(time.Hour))
	uassert.ErrorIs(t, err, ErrHasSubmission)
	uassert.True(t, b.Status == StatusSubmitted)
}

// Finding 2: the review window is now chosen per bounty, never below the
// board minimum (72h by default).
func TestIssue1_PerBountyReviewWindow(t *testing.T) {
	bd := NewBoard(Config{})
	b, err := bd.Post(poster, "Task", "", 5_000_000, time.Hour, 7*24*time.Hour, t0)
	urequire.NoError(t, err)
	bd.Claim(b.ID, squat, t0)
	bd.Submit(b.ID, squat, "x", t0.Add(time.Minute))

	_, err = bd.Collect(b.ID, squat, t0.Add(time.Minute+72*time.Hour+time.Second))
	uassert.ErrorIs(t, err, ErrReviewActive)

	_, err = bd.Collect(b.ID, squat, t0.Add(time.Minute+7*24*time.Hour+time.Second))
	urequire.NoError(t, err)

	_, err = bd.Post(poster, "Task", "", 5_000_000, time.Hour, 24*time.Hour, t0)
	uassert.ErrorIs(t, err, ErrBadReview)
}

// Finding 3: Approve must bind to the proof the poster reviewed.
func TestIssue1_ApproveBindsToReviewedProof(t *testing.T) {
	bd := NewBoard(Config{})
	b, _ := bd.Post(poster, "Task", "", 5_000_000, time.Hour, 72*time.Hour, t0)
	bd.Claim(b.ID, squat, t0)
	bd.Submit(b.ID, squat, "https://github.com/real/pr/1", t0)
	reviewed := b.Proof
	bd.Submit(b.ID, squat, "https://example.com/nothing", t0.Add(time.Second))

	_, err := bd.Approve(b.ID, poster, reviewed, t0.Add(2*time.Second))
	uassert.ErrorIs(t, err, ErrProofChanged)
	uassert.True(t, b.Status == StatusSubmitted)
	uassert.Equal(t, int64(0), bd.TotalPaid())

	// the poster reviews the new proof and decides explicitly
	_, err = bd.Approve(b.ID, poster, "https://example.com/nothing", t0.Add(3*time.Second))
	urequire.NoError(t, err)
	uassert.True(t, b.Status == StatusPaid)
}

// Finding 4: History is bounded; the "posted" event is always kept.
func TestIssue1_HistoryBounded(t *testing.T) {
	bd := NewBoard(Config{})
	b, _ := bd.Post(poster, "Task", "", 5_000_000, time.Hour, 72*time.Hour, t0)
	for i := 0; i < 200; i++ {
		bd.Claim(b.ID, squat, t0)
		bd.Unclaim(b.ID, squat, t0)
	}
	uassert.Equal(t, MaxHistory, len(b.History))
	uassert.Equal(t, 401-MaxHistory, b.HistoryDropped)
	uassert.Equal(t, "posted", b.History[0].Action)
	uassert.Equal(t, "released", b.History[len(b.History)-1].Action)
}
