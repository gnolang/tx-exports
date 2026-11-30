package guild

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

var (
	poster = testutils.TestAddress("poster")
	w1     = testutils.TestAddress("w1")
	w2     = testutils.TestAddress("w2")
	w3     = testutils.TestAddress("w3")
)

const (
	h0       = int64(1000)
	lease    = int64(600)
	review   = int64(1200)
	deadline = h0 + 10000
)

func newSlots(t *testing.T, total int64, slots int) *SlotsQuest {
	q, err := NewSlots(1, poster, "t", "s", total, slots, lease, review, deadline, h0)
	urequire.NoError(t, err)
	return q
}

func newContest(t *testing.T, reward int64, max int) *ContestQuest {
	q, err := NewContest(1, poster, "t", "s", reward, max, review, deadline, h0)
	urequire.NoError(t, err)
	return q
}

// ── NewSlots validation ─────────────────────────────────────────────────

func TestNewSlots_Errors(t *testing.T) {
	if _, err := NewSlots(1, "", "t", "", 9, 3, lease, review, deadline, h0); err != ErrInvalidPoster {
		t.Fatalf("poster: %v", err)
	}
	if _, err := NewSlots(1, poster, " ", "", 9, 3, lease, review, deadline, h0); err != ErrEmptyTitle {
		t.Fatalf("title: %v", err)
	}
	if _, err := NewSlots(1, poster, strings.Repeat("x", 81), "", 9, 3, lease, review, deadline, h0); err != ErrTitleTooLong {
		t.Fatalf("long title: %v", err)
	}
	if _, err := NewSlots(1, poster, "t", strings.Repeat("x", 2001), 9, 3, lease, review, deadline, h0); err != ErrSpecTooLong {
		t.Fatalf("spec: %v", err)
	}
	if _, err := NewSlots(1, poster, "t", "", 0, 3, lease, review, deadline, h0); err != ErrInvalidReward {
		t.Fatalf("reward: %v", err)
	}
	for _, s := range []int{0, -1, 11} {
		if _, err := NewSlots(1, poster, "t", "", 9, s, lease, review, deadline, h0); err != ErrInvalidSlots {
			t.Fatalf("slots %d: %v", s, err)
		}
	}
	if _, err := NewSlots(1, poster, "t", "", 10, 3, lease, review, deadline, h0); err != ErrRewardNotDivisible {
		t.Fatalf("divisibility: %v", err)
	}
	if _, err := NewSlots(1, poster, "t", "", 9, 3, 99, review, deadline, h0); err != ErrInvalidLease {
		t.Fatalf("lease: %v", err)
	}
	if _, err := NewSlots(1, poster, "t", "", 9, 3, lease, 500001, deadline, h0); err != ErrInvalidReview {
		t.Fatalf("review: %v", err)
	}
	if _, err := NewSlots(1, poster, "t", "", 9, 3, lease, review, h0+lease, h0); err != ErrInvalidDeadline {
		t.Fatalf("deadline: %v", err)
	}
}

func TestNewSlots_Happy(t *testing.T) {
	q := newSlots(t, 9, 3)
	uassert.Equal(t, int64(3), q.Share())
	uassert.Equal(t, int64(9), q.Total())
	uassert.Equal(t, 3, q.SlotCount())
	uassert.Equal(t, int64(9), q.Escrowed())
	uassert.Equal(t, "open", q.Phase(h0))
	uassert.Equal(t, 1, len(q.History()))
}

// ── Claim ────────────────────────────────────────────────────────────────

func TestClaim_HappyAndLowestFree(t *testing.T) {
	q := newSlots(t, 9, 3)
	i, err := q.Claim(w1, h0)
	urequire.NoError(t, err)
	uassert.Equal(t, 0, i)
	i, err = q.Claim(w2, h0)
	urequire.NoError(t, err)
	uassert.Equal(t, 1, i)
	i, err = q.Claim(w3, h0)
	urequire.NoError(t, err)
	uassert.Equal(t, 2, i)
	if _, err := q.Claim(testutils.TestAddress("w4"), h0); err != ErrNoFreeSlot {
		t.Fatalf("full: %v", err)
	}
}

func TestClaim_Errors(t *testing.T) {
	q := newSlots(t, 9, 3)
	if _, err := q.Claim(poster, h0); err != ErrSelfClaim {
		t.Fatalf("self: %v", err)
	}
	if _, err := q.Claim(w1, deadline); err != ErrPastDeadline {
		t.Fatalf("deadline: %v", err)
	}
	if _, err := q.Claim(w1, h0); err != nil {
		t.Fatalf("first claim should succeed: %v", err)
	}
	if _, err := q.Claim(w1, h0+1); err != ErrAlreadyWorking {
		t.Fatalf("double claim: %v", err)
	}
}

func TestClaim_LapsedReclaimExpiredEvent(t *testing.T) {
	q := newSlots(t, 9, 3)
	if _, err := q.Claim(w1, h0); err != nil {
		t.Fatal(err)
	}
	past := h0 + lease + 1
	i, err := q.Claim(w2, past)
	urequire.NoError(t, err)
	uassert.Equal(t, 0, i)
	// the same worker may also re-claim their own lapsed slot
	q2 := newSlots(t, 9, 3)
	if _, err := q2.Claim(w1, h0); err != nil {
		t.Fatal(err)
	}
	i, err = q2.Claim(w1, past)
	urequire.NoError(t, err)
	uassert.Equal(t, 0, i)
	var sawExpired bool
	for _, e := range q2.History() {
		if e.Action == "expired" {
			sawExpired = true
		}
	}
	uassert.True(t, sawExpired)
}

// ── Submit ───────────────────────────────────────────────────────────────

func TestSubmit_Flow(t *testing.T) {
	q := newSlots(t, 9, 3)
	if _, err := q.Submit(w1, h0, "https://x", "n"); err != ErrNotClaimed {
		t.Fatalf("unclaimed: %v", err)
	}
	if _, err := q.Claim(w1, h0); err != nil {
		t.Fatal(err)
	}
	if _, err := q.Submit(w2, h0, "https://x", "n"); err != ErrNotClaimed {
		t.Fatalf("wrong worker: %v", err)
	}
	if _, err := q.Submit(w1, h0+lease+1, "https://x", "n"); err != ErrLeaseExpired {
		t.Fatalf("expired: %v", err)
	}
	if _, err := q.Submit(w1, h0, " ", "n"); err != ErrProofURLEmpty {
		t.Fatalf("proof: %v", err)
	}
	if _, err := q.Submit(w1, h0, strings.Repeat("u", 301), "n"); err != ErrProofURLTooLong {
		t.Fatalf("url len: %v", err)
	}
	if _, err := q.Submit(w1, h0, "https://x", strings.Repeat("n", 501)); err != ErrNoteTooLong {
		t.Fatalf("note: %v", err)
	}
	i, err := q.Submit(w1, h0+lease, "https://x", "n") // AT leaseEnd still ok
	urequire.NoError(t, err)
	uassert.Equal(t, 0, i)
	uassert.Equal(t, "open", q.Phase(h0+lease)) // other slots still free
}

// ── Accept / Reject / AutoAccept ────────────────────────────────────────

func TestAccept(t *testing.T) {
	q := newSlots(t, 9, 3)
	if _, err := q.Claim(w1, h0); err != nil {
		t.Fatal(err)
	}
	if _, err := q.Submit(w1, h0, "https://x", ""); err != nil {
		t.Fatal(err)
	}
	if err := q.Accept(w1, h0, 0); err != ErrNotPoster {
		t.Fatalf("non-poster: %v", err)
	}
	if err := q.Accept(poster, h0, 3); err != ErrBadIndex {
		t.Fatalf("idx: %v", err)
	}
	if err := q.Accept(poster, h0, 1); err != ErrNotSubmitted {
		t.Fatalf("free slot: %v", err)
	}
	urequire.NoError(t, q.Accept(poster, h0+999999, 0)) // no time limit
	uassert.Equal(t, int64(6), q.Escrowed())
}

func TestReject_ReopensVsRefunds(t *testing.T) {
	q := newSlots(t, 9, 3)
	if _, err := q.Claim(w1, h0); err != nil {
		t.Fatal(err)
	}
	if _, err := q.Submit(w1, h0, "https://x", ""); err != nil {
		t.Fatal(err)
	}
	if _, err := q.Reject(w1, h0, 0, "no"); err != ErrNotPoster {
		t.Fatalf("non-poster: %v", err)
	}
	if _, err := q.Reject(poster, h0+review+1, 0, "no"); err != ErrReviewClosed {
		t.Fatalf("closed window: %v", err)
	}
	if _, err := q.Reject(poster, h0, 0, strings.Repeat("r", 501)); err != ErrReasonTooLong {
		t.Fatalf("reason: %v", err)
	}
	amt, err := q.Reject(poster, h0+review, 0, "no") // AT review end still ok
	urequire.NoError(t, err)
	uassert.Equal(t, int64(0), amt)
	uassert.Equal(t, "free", q.Slot(0).Status.String())
	// rejected slot can be re-claimed by anyone, incl. same worker
	i, err := q.Claim(w1, h0+review)
	urequire.NoError(t, err)
	uassert.Equal(t, 0, i)
}

func TestReject_AfterDeadlineRefunds(t *testing.T) {
	q := newSlots(t, 9, 3)
	late := deadline - lease - 10
	if _, err := q.Claim(w1, late); err != nil {
		t.Fatal(err)
	}
	if _, err := q.Submit(w1, late, "https://x", ""); err != nil {
		t.Fatal(err)
	}
	// submit before deadline, reject after it (still inside review)
	h := late + review - 50
	amt, err := q.Reject(poster, h, 0, "no")
	urequire.NoError(t, err)
	uassert.Equal(t, int64(3), amt) // share back, slot -> Refunded
	uassert.Equal(t, "refunded", q.Slot(0).Status.String())
	uassert.Equal(t, int64(6), q.Escrowed())
}

func TestAutoAccept(t *testing.T) {
	q := newSlots(t, 9, 3)
	if _, err := q.AutoAccept(w1, h0); err != ErrNotSubmitted {
		t.Fatalf("nothing: %v", err)
	}
	if _, err := q.Claim(w1, h0); err != nil {
		t.Fatal(err)
	}
	if _, err := q.Submit(w1, h0, "https://x", ""); err != nil {
		t.Fatal(err)
	}
	if _, err := q.AutoAccept(w2, h0+review+1); err != ErrNotSubmitted {
		t.Fatalf("wrong worker: %v", err)
	}
	if _, err := q.AutoAccept(w1, h0+review); err != ErrReviewOpen {
		t.Fatalf("too early: %v", err)
	}
	i, err := q.AutoAccept(w1, h0+review+1)
	urequire.NoError(t, err)
	uassert.Equal(t, 0, i)
	uassert.True(t, q.Slot(0).AutoPaid)
	uassert.Equal(t, "open", q.Phase(h0+review+1)) // 2 free slots, deadline not reached
}

// ── Cancel / Refund ─────────────────────────────────────────────────────

func TestCancel_MixedSlots(t *testing.T) {
	q := newSlots(t, 9, 3)
	if _, err := q.Claim(w1, h0); err != nil {
		t.Fatal(err)
	}
	amt, err := q.Cancel(poster, h0)
	urequire.NoError(t, err)
	uassert.Equal(t, int64(6), amt) // 2 free slots refunded
	uassert.Equal(t, "in progress", q.Phase(h0))
	uassert.Equal(t, "claimed", q.Slot(0).Status.String()) // worker continues
	if _, err := q.Cancel(poster, h0+1); err != ErrQuestClosed {
		t.Fatalf("re-cancel: %v", err)
	}
	if _, err := q.Claim(w2, h0+1); err != ErrQuestClosed {
		t.Fatalf("claim on closed: %v", err)
	}
}

func TestRefund_Mixed(t *testing.T) {
	q := newSlots(t, 9, 3)
	if _, err := q.Claim(w1, h0); err != nil {
		t.Fatal(err)
	}
	if _, err := q.Claim(w2, h0); err != nil {
		t.Fatal(err)
	}
	if _, err := q.Submit(w1, h0, "https://x", ""); err != nil {
		t.Fatal(err)
	}
	if _, err := q.Refund(w1, deadline); err != ErrNotPoster {
		t.Fatalf("non-poster: %v", err)
	}
	if _, err := q.Refund(poster, deadline-1); err != ErrBeforeDeadline {
		t.Fatalf("early: %v", err)
	}
	amt, err := q.Refund(poster, deadline)
	urequire.NoError(t, err)
	uassert.Equal(t, int64(6), amt) // never-claimed slot + lapsed claim both read Free
	uassert.Equal(t, "refunded", q.Slot(2).Status.String())
	uassert.Equal(t, int64(3), q.Escrowed()) // submitted slot only
}

func TestRefund_NothingLeft(t *testing.T) {
	q := newSlots(t, 9, 3)
	if _, err := q.Claim(w1, h0); err != nil {
		t.Fatal(err)
	}
	if _, err := q.Submit(w1, h0, "https://x", ""); err != nil {
		t.Fatal(err)
	}
	if _, err := q.AutoAccept(w1, h0+review+1); err != nil {
		t.Fatal(err)
	}
	if _, err := q.Claim(w2, deadline-lease); err != nil { // leaseEnd == deadline: still live
		t.Fatal(err)
	}
	if _, err := q.Claim(w3, deadline-lease); err != nil {
		t.Fatal(err)
	}
	// all three slots held: paid / claimed / claimed — nothing free
	if _, err := q.Refund(poster, deadline); err != ErrNothingToRefund {
		t.Fatalf("expected ErrNothingToRefund, got %v", err)
	}
}

// ── Contest ─────────────────────────────────────────────────────────────

func TestNewContest_Errors(t *testing.T) {
	if _, err := NewContest(1, "", "t", "", 5, 3, review, deadline, h0); err != ErrInvalidPoster {
		t.Fatalf("poster: %v", err)
	}
	if _, err := NewContest(1, poster, "t", "", 0, 3, review, deadline, h0); err != ErrInvalidReward {
		t.Fatalf("reward: %v", err)
	}
	for _, m := range []int{0, -1, 21} {
		if _, err := NewContest(1, poster, "t", "", 5, m, review, deadline, h0); err != ErrInvalidMaxEntries {
			t.Fatalf("max %d: %v", m, err)
		}
	}
	if _, err := NewContest(1, poster, "t", "", 2, 3, review, deadline, h0); err != ErrRewardTooSmall {
		t.Fatalf("reward floor: %v", err)
	}
	if _, err := NewContest(1, poster, "t", "", 3, 3, review, deadline, h0); err != nil {
		t.Fatalf("reward == maxEntries should pass: %v", err)
	}
	if _, err := NewContest(1, poster, "t", "", 5, 3, 99, deadline, h0); err != ErrInvalidReview {
		t.Fatalf("review: %v", err)
	}
	if _, err := NewContest(1, poster, "t", "", 5, 3, review, h0+MinBlocks, h0); err != ErrInvalidDeadline {
		t.Fatalf("deadline: %v", err)
	}
}

func TestEnter_Errors(t *testing.T) {
	q := newContest(t, 5, 2)
	if _, err := q.Enter(poster, h0, "https://x", ""); err != ErrSelfClaim {
		t.Fatalf("self: %v", err)
	}
	if _, err := q.Enter(w1, deadline, "https://x", ""); err != ErrPastDeadline {
		t.Fatalf("deadline: %v", err)
	}
	if _, err := q.Enter(w1, h0, " ", ""); err != ErrProofURLEmpty {
		t.Fatalf("proof: %v", err)
	}
	i, err := q.Enter(w1, h0, "https://a", "")
	urequire.NoError(t, err)
	uassert.Equal(t, 0, i)
	if _, err := q.Enter(w1, h0, "https://b", ""); err != ErrAlreadyEntered {
		t.Fatalf("dup: %v", err)
	}
	if _, err := q.Enter(w2, h0, "https://b", ""); err != nil {
		t.Fatal(err)
	}
	if _, err := q.Enter(w3, h0, "https://c", ""); err != ErrContestFull {
		t.Fatalf("full: %v", err)
	}
}

func TestDisqualify(t *testing.T) {
	q := newContest(t, 5, 3)
	if _, err := q.Enter(w1, h0, "https://a", ""); err != nil {
		t.Fatal(err)
	}
	if _, err := q.Enter(w2, h0, "https://b", ""); err != nil {
		t.Fatal(err)
	}
	if err := q.Disqualify(w1, h0, 0, "bad"); err != ErrNotPoster {
		t.Fatalf("non-poster: %v", err)
	}
	if err := q.Disqualify(poster, h0, 4, "bad"); err != ErrBadIndex {
		t.Fatalf("idx: %v", err)
	}
	if err := q.Disqualify(poster, h0, 0, strings.Repeat("r", 501)); err != ErrReasonTooLong {
		t.Fatalf("reason: %v", err)
	}
	urequire.NoError(t, q.Disqualify(poster, h0, 0, "bad"))
	if err := q.Disqualify(poster, h0, 0, "again"); err != ErrEntryDisqualified {
		t.Fatalf("twice: %v", err)
	}
	// disqualified entry still counts as "already entered"
	if _, err := q.Enter(w1, h0, "https://b", ""); err != ErrAlreadyEntered {
		t.Fatalf("re-enter: %v", err)
	}
	if err := q.Disqualify(poster, deadline+review+1, 1, "late"); err != ErrJudgingOver {
		t.Fatalf("window: %v", err)
	}
}

func TestAward_Window(t *testing.T) {
	q := newContest(t, 5, 3)
	if _, err := q.Enter(w1, h0, "https://a", ""); err != nil {
		t.Fatal(err)
	}
	if _, err := q.Enter(w2, h0, "https://b", ""); err != nil {
		t.Fatal(err)
	}
	if err := q.Award(w1, deadline, 0); err != ErrNotPoster {
		t.Fatalf("non-poster: %v", err)
	}
	if err := q.Award(poster, deadline-1, 0); err != ErrBeforeDeadline {
		t.Fatalf("early: %v", err)
	}
	if err := q.Award(poster, deadline+review+1, 0); err != ErrJudgingOver {
		t.Fatalf("past: %v", err)
	}
	if err := q.Award(poster, deadline, 7); err != ErrBadIndex {
		t.Fatalf("idx: %v", err)
	}
	urequire.NoError(t, q.Disqualify(poster, deadline, 1, "bad"))
	if err := q.Award(poster, deadline, 1); err != ErrEntryDisqualified {
		t.Fatalf("dq winner: %v", err)
	}
	urequire.NoError(t, q.Award(poster, deadline+review, 0)) // AT judge end ok
	uassert.Equal(t, 0, q.Winner())
	uassert.Equal(t, "awarded", q.Phase(deadline+review))
	if err := q.Award(poster, deadline+review, 0); err != ErrWinnerChosen {
		t.Fatalf("re-award: %v", err)
	}
}

func TestSplit(t *testing.T) {
	q := newContest(t, 10, 4) // 10 ugnot / 3 valid = 3 each, remainder 1
	if _, _, _, err := q.Split(h0); err != ErrJudgingNotOver {
		t.Fatalf("early: %v", err)
	}
	for i, w := range []address{w1, w2, w3} {
		_ = i
		if _, err := q.Enter(w, h0, "https://x", ""); err != nil {
			t.Fatal(err)
		}
	}
	if err := q.Disqualify(poster, h0, 2, "bad"); err != nil {
		t.Fatal(err)
	}
	payees, share, rem, err := q.Split(deadline + review + 1)
	urequire.NoError(t, err)
	uassert.Equal(t, 2, len(payees))
	uassert.Equal(t, int64(5), share)
	uassert.Equal(t, int64(0), rem)
	uassert.Equal(t, "split", q.Phase(deadline+review+1))
	if _, _, _, err := q.Split(deadline + review + 2); err != ErrQuestClosed {
		t.Fatalf("re-split: %v", err)
	}
}

func TestSplit_Remainder(t *testing.T) {
	q := newContest(t, 10, 3) // 10/3 = 3 each, remainder 1 -> poster
	for _, w := range []address{w1, w2, w3} {
		if _, err := q.Enter(w, h0, "https://x", ""); err != nil {
			t.Fatal(err)
		}
	}
	payees, share, rem, err := q.Split(deadline + review + 1)
	urequire.NoError(t, err)
	uassert.Equal(t, 3, len(payees))
	uassert.Equal(t, int64(3), share)
	uassert.Equal(t, int64(1), rem)
}

func TestSplit_NoValid(t *testing.T) {
	q := newContest(t, 5, 2)
	if _, err := q.Enter(w1, h0, "https://x", ""); err != nil {
		t.Fatal(err)
	}
	if err := q.Disqualify(poster, h0, 0, "bad"); err != nil {
		t.Fatal(err)
	}
	if _, _, _, err := q.Split(deadline + review + 1); err != ErrNoValidEntries {
		t.Fatalf("expected ErrNoValidEntries, got %v", err)
	}
}

func TestContestRefund(t *testing.T) {
	q := newContest(t, 5, 3)
	if _, err := q.Refund(w1, deadline); err != ErrNotPoster {
		t.Fatalf("non-poster: %v", err)
	}
	if _, err := q.Refund(poster, deadline-1); err != ErrBeforeDeadline {
		t.Fatalf("early: %v", err)
	}
	if _, err := q.Enter(w1, h0, "https://x", ""); err != nil {
		t.Fatal(err)
	}
	if _, err := q.Refund(poster, deadline); err != ErrHasEntries {
		t.Fatalf("with entries: %v", err)
	}
	if err := q.Disqualify(poster, deadline, 0, "bad"); err != nil {
		t.Fatal(err)
	}
	amt, err := q.Refund(poster, deadline)
	urequire.NoError(t, err)
	uassert.Equal(t, int64(5), amt)
	uassert.Equal(t, "refunded", q.Phase(deadline))
	// a settled contest reports ErrQuestClosed on award, not ErrWinnerChosen
	if err := q.Award(poster, deadline, 0); err != ErrQuestClosed {
		t.Fatalf("award on refunded: %v", err)
	}
}

func TestContestCancel(t *testing.T) {
	q := newContest(t, 5, 3)
	if _, err := q.Cancel(w1, h0); err != ErrNotPoster {
		t.Fatalf("non-poster: %v", err)
	}
	if _, err := q.Enter(w1, h0, "https://x", ""); err != nil {
		t.Fatal(err)
	}
	if _, err := q.Cancel(poster, h0); err != ErrHasEntries {
		t.Fatalf("with entries: %v", err)
	}
	q2 := newContest(t, 5, 3)
	if _, err := q2.Cancel(poster, deadline); err != ErrPastDeadline {
		t.Fatalf("past deadline: %v", err)
	}
	amt, err := q2.Cancel(poster, deadline-1)
	urequire.NoError(t, err)
	uassert.Equal(t, int64(5), amt)
	uassert.Equal(t, "cancelled", q2.Phase(deadline-1))
}

// ── Copies / getters ────────────────────────────────────────────────────

func TestGetters_ReturnCopies(t *testing.T) {
	q := newSlots(t, 9, 3)
	if _, err := q.Claim(w1, h0); err != nil {
		t.Fatal(err)
	}
	v := q.Slot(0)
	v.Worker = w2
	v.Status = SlotPaid
	uassert.Equal(t, w1.String(), q.Slot(0).Worker.String())
	uassert.Equal(t, "claimed", q.Slot(0).Status.String())
	hist := q.History()
	hist[0].Action = "hacked"
	uassert.Equal(t, "posted", q.History()[0].Action)

	c := newContest(t, 5, 3)
	if _, err := c.Enter(w1, h0, "https://x", ""); err != nil {
		t.Fatal(err)
	}
	e := c.Entry(0)
	e.Worker = w2
	e.Disqualified = true
	uassert.Equal(t, w1.String(), c.Entry(0).Worker.String())
	uassert.False(t, c.Entry(0).Disqualified)
	ch := c.History()
	ch[0].Action = "hacked"
	uassert.Equal(t, "posted", c.History()[0].Action)
	uassert.Equal(t, -1, c.Winner())
	uassert.Equal(t, "contest", c.Kind().String())
	uassert.Equal(t, "slots", q.Kind().String())
}

func TestLiveAndEscrowed(t *testing.T) {
	q := newSlots(t, 4, 2)
	uassert.True(t, q.Live(h0))
	if _, err := q.Claim(w1, h0); err != nil {
		t.Fatal(err)
	}
	if _, err := q.Submit(w1, h0, "https://x", ""); err != nil {
		t.Fatal(err)
	}
	if err := q.Accept(poster, h0, 0); err != nil {
		t.Fatal(err)
	}
	uassert.Equal(t, int64(2), q.Escrowed())
	if _, err := q.Refund(poster, deadline); err != nil {
		t.Fatal(err)
	}
	uassert.Equal(t, int64(0), q.Escrowed())
	uassert.False(t, q.Live(deadline))

	c := newContest(t, 5, 3)
	uassert.Equal(t, int64(5), c.Escrowed())
	uassert.True(t, c.Live(h0))
	if _, err := c.Cancel(poster, h0); err != nil {
		t.Fatal(err)
	}
	uassert.Equal(t, int64(0), c.Escrowed())
	uassert.False(t, c.Live(h0))
}
