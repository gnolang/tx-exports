package quest2

import "testing"

var (
	poster   = address("g1poster00000000000000000000000000000000")
	claimant = address("g1claimant000000000000000000000000000000")
	stranger = address("g1stranger000000000000000000000000000000")
)

func openQuest() *Quest {
	return &Quest{
		ID: 1, Poster: poster, Title: "Sweep the tavern floor",
		Reward: 5000000, Status: Open,
		CreatedHeight: 100, Deadline: 200, ReviewPeriod: 50,
	}
}

func claimedQuest() *Quest {
	q := openQuest()
	q.Status = Claimed
	q.Claimant = claimant
	return q
}

func submittedQuest() *Quest {
	q := claimedQuest()
	q.Status = Submitted
	q.SubmittedHeight = 150
	q.ReviewDeadline = 200
	q.Proof = "https://example.com/proof"
	return q
}

func allow(t *testing.T, q *Quest, a Action, actor address, h int64) {
	t.Helper()
	if r := Guard(q, a, actor, h); r != "" {
		t.Fatalf("expected allow, got %q", r)
	}
}

func deny(t *testing.T, q *Quest, a Action, actor address, h int64) {
	t.Helper()
	if r := Guard(q, a, actor, h); r == "" {
		t.Fatalf("expected deny, got allow")
	}
}

func TestClaimRules(t *testing.T) {
	q := openQuest()
	allow(t, q, Claim, claimant, 150)
	allow(t, q, Claim, claimant, 200) // deadline itself is still valid
	deny(t, q, Claim, poster, 150)    // self-claim
	deny(t, q, Claim, claimant, 201)  // after deadline
	deny(t, claimedQuest(), Claim, stranger, 150) // double claim
}

func TestSubmitRules(t *testing.T) {
	q := claimedQuest()
	allow(t, q, Submit, claimant, 200)
	deny(t, q, Submit, stranger, 150) // non-claimant
	deny(t, q, Submit, poster, 150)
	deny(t, q, Submit, claimant, 201) // after deadline
	deny(t, openQuest(), Submit, claimant, 150)
}

func TestApproveRules(t *testing.T) {
	q := submittedQuest()
	allow(t, q, Approve, poster, 160)
	allow(t, q, Approve, poster, 500) // poster may approve late, until timeout resolves
	deny(t, q, Approve, claimant, 160)
	deny(t, q, Approve, stranger, 160)
	deny(t, claimedQuest(), Approve, poster, 160)
}

func TestRejectRules(t *testing.T) {
	q := submittedQuest()
	allow(t, q, Reject, poster, 160)
	deny(t, q, Reject, claimant, 160)
	deny(t, q, Reject, poster, 201) // too late to reopen; timeout path governs
	q.Rejections = MaxRejections
	deny(t, q, Reject, poster, 160) // rejection limit
}

func TestCancelRules(t *testing.T) {
	q := openQuest()
	allow(t, q, Cancel, poster, 150)
	deny(t, q, Cancel, stranger, 150)
	deny(t, claimedQuest(), Cancel, poster, 150)   // no cancel after claim
	deny(t, submittedQuest(), Cancel, poster, 150) // no cancel after submit
}

func TestExpireRules(t *testing.T) {
	deny(t, openQuest(), Expire, stranger, 200) // deadline not yet passed
	allow(t, openQuest(), Expire, stranger, 201)
	allow(t, claimedQuest(), Expire, stranger, 201) // squatted claim expires too
	deny(t, submittedQuest(), Expire, stranger, 201)
}

func TestTimeoutRules(t *testing.T) {
	q := submittedQuest() // review deadline 200
	deny(t, q, ResolveTimeout, claimant, 200) // boundary: still running
	allow(t, q, ResolveTimeout, claimant, 201)
	deny(t, q, ResolveTimeout, poster, 201)
	deny(t, q, ResolveTimeout, stranger, 201)
	deny(t, claimedQuest(), ResolveTimeout, claimant, 201)
}

func TestTerminalStatesAreClosed(t *testing.T) {
	for _, s := range []Status{Paid, Cancelled, Expired} {
		q := openQuest()
		q.Status = s
		for _, a := range []Action{Claim, Submit, Approve, Reject, Cancel, Expire, ResolveTimeout} {
			deny(t, q, a, poster, 150)
			deny(t, q, a, claimant, 150)
		}
	}
}

func TestValidateNew(t *testing.T) {
	if r := ValidateNew("T", "d", 1, 200, 50, 100); r != "" {
		t.Fatalf("valid params rejected: %q", r)
	}
	if r := ValidateNew("", "d", 1, 200, 50, 100); r == "" {
		t.Fatal("empty title accepted")
	}
	if r := ValidateNew("T", "d", 0, 200, 50, 100); r == "" {
		t.Fatal("zero reward accepted")
	}
	if r := ValidateNew("T", "d", 1, 100, 50, 100); r == "" {
		t.Fatal("past deadline accepted")
	}
	if r := ValidateNew("T", "d", 1, 200, 0, 100); r == "" {
		t.Fatal("zero review period accepted")
	}
}

func TestGuardRejectsUnknownAndNil(t *testing.T) {
	q := openQuest()
	if r := Guard(q, Action(999), poster, 150); r != "unknown action" {
		t.Fatalf("unknown action not rejected: %q", r)
	}
	if r := Guard(nil, Claim, poster, 150); r != "quest is nil" {
		t.Fatalf("nil quest not rejected: %q", r)
	}
}

func TestValidateNewBounds(t *testing.T) {
	if r := ValidateNew("   ", "d", 1, 200, 50, 100); r == "" {
		t.Fatal("whitespace-only title accepted")
	}
	if r := ValidateNew("T", "d", 1, 200, MaxReviewPeriod+1, 100); r == "" {
		t.Fatal("oversized review period accepted")
	}
	if r := ValidateNew("T", "d", 1, 100+MaxQuestDuration+1, 50, 100); r == "" {
		t.Fatal("deadline beyond max duration accepted")
	}
	if r := ValidateNew("T", "d", 1, 100+MaxQuestDuration, MaxReviewPeriod, 100); r != "" {
		t.Fatalf("boundary values rejected: %q", r)
	}
}
