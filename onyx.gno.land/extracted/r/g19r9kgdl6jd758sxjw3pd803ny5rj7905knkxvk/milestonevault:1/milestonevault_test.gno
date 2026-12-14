package milestonevault

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
)

// Actors. Addresses must satisfy the realm's g1 + 40-char validation.
var (
	sponsor   = testAddr("s")
	builder   = testAddr("b")
	reviewer1 = testAddr("1")
	reviewer2 = testAddr("2")
	reviewer3 = testAddr("3")
	outsider  = testAddr("x")
)

const evidenceHash = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

func testAddr(c string) address {
	return address("g1" + strings.Repeat(c, 38))
}

func resetState() {
	grants = nil
	stats = nil
	nextID = 0
	locked, released, refunded = 0, 0, 0
	testing.SetOriginSend(chain.Coins{})
}

// fundVault gives the realm real coins to pay out with, mirroring what the
// sponsor's -send envelope does on chain.
func fundVault(cur realm, amount int64) {
	testing.IssueCoins(chain.PackageAddress("gno.land/r/sanubari1994/milestonevault"), chain.Coins{{Denom: Denom, Amount: amount}})
}

func balanceOf(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, Denom)
}

// expectPanic asserts fn aborts with a message containing substr. It uses
// revive(), not recover(): a panic that crosses a realm boundary is an
// abort and recover() cannot catch it. Note it cannot exercise
// CreateGrant's validation, because a closure call is not a user call and
// the IsUserCall guard fires first; those cases are separate tests below
// that call CreateGrant directly from the test body.
func expectPanic(t *testing.T, substr string, fn func()) {
	t.Helper()
	var local any
	r := revive(func() {
		defer func() { local = recover() }()
		fn()
	})
	if r == nil {
		r = local
	}
	if r == nil {
		t.Fatalf("expected panic containing %q, got none", substr)
	}
	msg, _ := r.(string)
	if !strings.Contains(msg, substr) {
		t.Fatalf("expected panic containing %q, got %q", substr, msg)
	}
}

// prepGrant funds the vault and sets the send envelope for the standard
// grant (2 + 3 GNOT, 3 reviewers, quorum 2, 48h dispute window). The
// CreateGrant call itself must happen in the test body: a crossing call
// made from a helper sees the package realm as Previous(), not the
// SetRealm'd user.
func prepGrant(cur realm) {
	testing.SetOriginSend(chain.Coins{{Denom: Denom, Amount: 5000000}})
	fundVault(cur, 5000000)
}

var stdReviewers = string(reviewer1) + "," + string(reviewer2) + "," + string(reviewer3)

func TestCreateGrantLocksEscrow(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.Coins{})
	prepGrant(cur)
	id := CreateGrant(cross(cur), builder, "Ship the thing", "Two tranches", stdReviewers, 2, 48, 24*30, "Prototype:2000000;Launch:3000000")
	testing.SetOriginSend(chain.Coins{})
	if id != 1 || GrantCount() != 1 {
		t.Fatalf("expected grant 1, got id=%d count=%d", id, GrantCount())
	}
	if EscrowLocked() != 5000000 {
		t.Fatalf("expected 5 GNOT locked, got %d", EscrowLocked())
	}
	l, r, back := Totals()
	if l != 5000000 || r != 0 || back != 0 {
		t.Fatalf("bad totals %d %d %d", l, r, back)
	}
	g := grants[0]
	if g.Sponsor != sponsor || g.Builder != builder || len(g.Milestones) != 2 {
		t.Fatalf("grant fields wrong: %+v", g)
	}
}

func TestValidateCreateGrantRejectsBadInput(cur realm, t *testing.T) {
	reviewers := string(reviewer1) + "," + string(reviewer2)
	cases := []struct {
		name string
		fn   func()
		want string
	}{
		{"amount mismatch", func() {
			validateCreateGrant(sponsor, builder, "T", "", reviewers, 1, 48, 100, "Only:1000000", 999)
		}, "milestones sum to"},
		{"sponsor is builder", func() {
			validateCreateGrant(sponsor, sponsor, "T", "", reviewers, 1, 48, 100, "Only:1000000", 1000000)
		}, "must differ"},
		{"reviewer is sponsor", func() {
			validateCreateGrant(sponsor, builder, "T", "", string(sponsor), 1, 48, 100, "Only:1000000", 1000000)
		}, "independent"},
		{"duplicate reviewer", func() {
			validateCreateGrant(sponsor, builder, "T", "", string(reviewer1)+","+string(reviewer1), 1, 48, 100, "Only:1000000", 1000000)
		}, "duplicate reviewer"},
		{"quorum too high", func() {
			validateCreateGrant(sponsor, builder, "T", "", reviewers, 3, 48, 100, "Only:1000000", 1000000)
		}, "quorum"},
		{"bad spec", func() {
			validateCreateGrant(sponsor, builder, "T", "", reviewers, 1, 48, 100, "NoAmountHere", 1000000)
		}, "Title:amount"},
		{"tiny milestone", func() {
			validateCreateGrant(sponsor, builder, "T", "", reviewers, 1, 48, 100, "Dust:10", 10)
		}, "at least 1000"},
		{"empty title", func() {
			validateCreateGrant(sponsor, builder, "  ", "", reviewers, 1, 48, 100, "Only:1000000", 1000000)
		}, "title must be"},
		{"dispute window too long", func() {
			validateCreateGrant(sponsor, builder, "T", "", reviewers, 1, 721, 100, "Only:1000000", 1000000)
		}, "disputeHours"},
		{"bad builder address", func() {
			validateCreateGrant(sponsor, address("not-an-address"), "T", "", reviewers, 1, 48, 100, "Only:1000000", 1000000)
		}, "g1... address"},
	}
	for _, c := range cases {
		expectPanic(t, c.want, c.fn)
	}
}

func TestFullLifecyclePartialSettlement(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.Coins{})
	prepGrant(cur)
	id := CreateGrant(cross(cur), builder, "Ship the thing", "Two tranches", stdReviewers, 2, 48, 24*30, "Prototype:2000000;Launch:3000000")
	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(builder))
	testing.SetOriginSend(chain.Coins{})
	SubmitDeliverable(cross(cur), id, 0, "https://example.com/deliverable", evidenceHash)

	// One approval is not quorum yet.
	testing.SetRealm(testing.NewUserRealm(reviewer1))
	testing.SetOriginSend(chain.Coins{})
	if st := Vote(cross(cur), id, 0, true, 90, "solid"); st != StateInReview {
		t.Fatalf("expected in-review after 1 vote, got %s", st)
	}
	// Second approval reaches quorum: mean score (90+70)/2 = 80.
	testing.SetRealm(testing.NewUserRealm(reviewer2))
	testing.SetOriginSend(chain.Coins{})
	if st := Vote(cross(cur), id, 0, true, 70, "good, docs thin"); st != StateSettling {
		t.Fatalf("expected settling after quorum, got %s", st)
	}
	// Release inside the dispute window must fail.
	testing.SetRealm(testing.NewUserRealm(outsider))
	testing.SetOriginSend(chain.Coins{})
	expectPanic(t, "dispute window still open", func() { Release(cross(cur), id, 0) })

	// Window closes; anyone can release. 80% of 2 GNOT to builder.
	grants[0].Milestones[0].DisputeUntil = 1
	before := balanceOf(builder)
	testing.SetRealm(testing.NewUserRealm(outsider))
	testing.SetOriginSend(chain.Coins{})
	paidB, paidS := Release(cross(cur), id, 0)
	if paidB != 1600000 || paidS != 400000 {
		t.Fatalf("expected 1.6/0.4 GNOT split, got %d/%d", paidB, paidS)
	}
	if balanceOf(builder)-before != 1600000 {
		t.Fatalf("builder balance did not increase by the payout")
	}
	if EscrowLocked() != 3000000 {
		t.Fatalf("expected 3 GNOT still locked, got %d", EscrowLocked())
	}
	_, score := Reputation(builder)
	if score != 80 {
		t.Fatalf("expected builder score 80, got %d", score)
	}
	// Double release must fail.
	testing.SetRealm(testing.NewUserRealm(outsider))
	testing.SetOriginSend(chain.Coins{})
	expectPanic(t, "not settling", func() { Release(cross(cur), id, 0) })
}

func TestRejectResubmitThenApprove(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.Coins{})
	prepGrant(cur)
	id := CreateGrant(cross(cur), builder, "Ship the thing", "Two tranches", stdReviewers, 2, 48, 24*30, "Prototype:2000000;Launch:3000000")
	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(builder))
	testing.SetOriginSend(chain.Coins{})
	SubmitDeliverable(cross(cur), id, 0, "https://example.com/deliverable", evidenceHash)
	testing.SetRealm(testing.NewUserRealm(reviewer1))
	testing.SetOriginSend(chain.Coins{})
	Vote(cross(cur), id, 0, false, 20, "missing tests")
	// 2 rejects with quorum 2 of 3: quorum now impossible.
	testing.SetRealm(testing.NewUserRealm(reviewer2))
	testing.SetOriginSend(chain.Coins{})
	if st := Vote(cross(cur), id, 0, false, 30, "incomplete"); st != StateOpen {
		t.Fatalf("expected back to open after reject majority, got %s", st)
	}
	// Resubmission starts a fresh round; old votes cannot block new ones.
	testing.SetRealm(testing.NewUserRealm(builder))
	testing.SetOriginSend(chain.Coins{})
	SubmitDeliverable(cross(cur), id, 0, "https://example.com/deliverable", evidenceHash)
	testing.SetRealm(testing.NewUserRealm(reviewer1))
	testing.SetOriginSend(chain.Coins{})
	Vote(cross(cur), id, 0, true, 100, "fixed")
	testing.SetRealm(testing.NewUserRealm(reviewer2))
	testing.SetOriginSend(chain.Coins{})
	if st := Vote(cross(cur), id, 0, true, 100, "ship it"); st != StateSettling {
		t.Fatalf("expected settling, got %s", st)
	}
	grants[0].Milestones[0].DisputeUntil = 1
	testing.SetRealm(testing.NewUserRealm(outsider))
	testing.SetOriginSend(chain.Coins{})
	paidB, paidS := Release(cross(cur), id, 0)
	if paidB != 2000000 || paidS != 0 {
		t.Fatalf("100%% score must pay in full, got %d/%d", paidB, paidS)
	}
}

func TestAttemptsExhaustedRefundsSponsor(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.Coins{})
	prepGrant(cur)
	id := CreateGrant(cross(cur), builder, "Ship the thing", "Two tranches", stdReviewers, 2, 48, 24*30, "Prototype:2000000;Launch:3000000")
	testing.SetOriginSend(chain.Coins{})
	for attempt := 0; attempt < MaxAttempts; attempt++ {
		testing.SetRealm(testing.NewUserRealm(builder))
		testing.SetOriginSend(chain.Coins{})
		SubmitDeliverable(cross(cur), id, 1, "https://example.com/deliverable", evidenceHash)
		testing.SetRealm(testing.NewUserRealm(reviewer1))
		testing.SetOriginSend(chain.Coins{})
		Vote(cross(cur), id, 1, false, 10, "no")
		testing.SetRealm(testing.NewUserRealm(reviewer2))
		testing.SetOriginSend(chain.Coins{})
		Vote(cross(cur), id, 1, false, 10, "still no")
	}
	m := grants[0].Milestones[1]
	if m.State != StateRefunded || m.PaidSponsor != 3000000 {
		t.Fatalf("expected refunded 3 GNOT, got state=%s paid=%d", m.State, m.PaidSponsor)
	}
	if EscrowLocked() != 2000000 {
		t.Fatalf("only milestone 0 should remain locked, got %d", EscrowLocked())
	}
	// Builder reputation takes the refund dock.
	if findStats(builder).MilestonesRefunded != 1 {
		t.Fatalf("refund not recorded in builder stats")
	}
}

func TestDisputeFinalVoteApproves(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.Coins{})
	prepGrant(cur)
	id := CreateGrant(cross(cur), builder, "Ship the thing", "Two tranches", stdReviewers, 2, 48, 24*30, "Prototype:2000000;Launch:3000000")
	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(builder))
	testing.SetOriginSend(chain.Coins{})
	SubmitDeliverable(cross(cur), id, 0, "https://example.com/deliverable", evidenceHash)
	testing.SetRealm(testing.NewUserRealm(reviewer1))
	testing.SetOriginSend(chain.Coins{})
	Vote(cross(cur), id, 0, true, 60, "partial")
	testing.SetRealm(testing.NewUserRealm(reviewer2))
	testing.SetOriginSend(chain.Coins{})
	Vote(cross(cur), id, 0, true, 60, "partial")
	// Sponsor disputes the 60% score inside the window.
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.Coins{})
	Dispute(cross(cur), id, 0, "deliverable is actually complete, rescore")
	if grants[0].Milestones[0].State != StateDisputed {
		t.Fatalf("expected disputed state")
	}
	// Final round settles immediately at the new mean score.
	testing.SetRealm(testing.NewUserRealm(reviewer1))
	testing.SetOriginSend(chain.Coins{})
	Vote(cross(cur), id, 0, true, 100, "on recheck: complete")
	testing.SetRealm(testing.NewUserRealm(reviewer3))
	testing.SetOriginSend(chain.Coins{})
	if st := Vote(cross(cur), id, 0, true, 90, "agreed"); st != StateReleased {
		t.Fatalf("expected immediate release after final vote, got %s", st)
	}
	m := grants[0].Milestones[0]
	if m.PaidBuilder != 1900000 || m.PaidSponsor != 100000 {
		t.Fatalf("expected 95%% split, got %d/%d", m.PaidBuilder, m.PaidSponsor)
	}
	if findStats(builder).DisputesWon != 1 {
		t.Fatalf("builder should be credited the dispute win")
	}
}

func TestDisputeFinalVoteRejectsRefunds(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.Coins{})
	prepGrant(cur)
	id := CreateGrant(cross(cur), builder, "Ship the thing", "Two tranches", stdReviewers, 2, 48, 24*30, "Prototype:2000000;Launch:3000000")
	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(builder))
	testing.SetOriginSend(chain.Coins{})
	SubmitDeliverable(cross(cur), id, 0, "https://example.com/deliverable", evidenceHash)
	testing.SetRealm(testing.NewUserRealm(reviewer1))
	testing.SetOriginSend(chain.Coins{})
	Vote(cross(cur), id, 0, true, 100, "looks fine")
	testing.SetRealm(testing.NewUserRealm(reviewer2))
	testing.SetOriginSend(chain.Coins{})
	Vote(cross(cur), id, 0, true, 100, "ok")
	testing.SetRealm(testing.NewUserRealm(builder))
	testing.SetOriginSend(chain.Coins{})
	Dispute(cross(cur), id, 0, "score should stand")
	testing.SetRealm(testing.NewUserRealm(reviewer1))
	testing.SetOriginSend(chain.Coins{})
	Vote(cross(cur), id, 0, false, 0, "evidence hash does not match repo")
	testing.SetRealm(testing.NewUserRealm(reviewer2))
	testing.SetOriginSend(chain.Coins{})
	if st := Vote(cross(cur), id, 0, false, 0, "confirmed mismatch"); st != StateRefunded {
		t.Fatalf("expected refund after final reject, got %s", st)
	}
	if findStats(sponsor).DisputesWon != 1 {
		t.Fatalf("sponsor should be credited the dispute win")
	}
}

func TestCancelRefundsOnlyOpenMilestones(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.Coins{})
	prepGrant(cur)
	id := CreateGrant(cross(cur), builder, "Ship the thing", "Two tranches", stdReviewers, 2, 48, 24*30, "Prototype:2000000;Launch:3000000")
	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(builder))
	testing.SetOriginSend(chain.Coins{})
	SubmitDeliverable(cross(cur), id, 0, "https://example.com/deliverable", evidenceHash) // milestone 0 delivered: untouchable
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.Coins{})
	refund := CancelGrant(cross(cur), id)
	if refund != 3000000 {
		t.Fatalf("expected only the open 3 GNOT tranche refunded, got %d", refund)
	}
	if grants[0].Milestones[0].State != StateInReview {
		t.Fatalf("delivered milestone must survive cancellation")
	}
	// Builder can no longer submit the cancelled tranche.
	testing.SetRealm(testing.NewUserRealm(builder))
	testing.SetOriginSend(chain.Coins{})
	expectPanic(t, "cancelled", func() {
		SubmitDeliverable(cross(cur), id, 1, "https://example.com/x", evidenceHash)
	})
	// Non-sponsor cannot cancel.
	resetState()
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.Coins{})
	prepGrant(cur)
	id = CreateGrant(cross(cur), builder, "Ship the thing", "Two tranches", stdReviewers, 2, 48, 24*30, "Prototype:2000000;Launch:3000000")
	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(outsider))
	testing.SetOriginSend(chain.Coins{})
	expectPanic(t, "only the sponsor", func() { CancelGrant(cross(cur), id) })
}

func TestExpireAfterDeadline(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.Coins{})
	prepGrant(cur)
	id := CreateGrant(cross(cur), builder, "Ship the thing", "Two tranches", stdReviewers, 2, 48, 24*30, "Prototype:2000000;Launch:3000000")
	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.Coins{})
	expectPanic(t, "deadline has not passed", func() { ExpireMilestone(cross(cur), id, 0) })
	grants[0].Deadline = 1
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.Coins{})
	if amt := ExpireMilestone(cross(cur), id, 0); amt != 2000000 {
		t.Fatalf("expected 2 GNOT back, got %d", amt)
	}
	// And the builder can no longer submit against it.
	testing.SetRealm(testing.NewUserRealm(builder))
	testing.SetOriginSend(chain.Coins{})
	expectPanic(t, "not open", func() {
		SubmitDeliverable(cross(cur), id, 0, "https://example.com/x", evidenceHash)
	})
}

func TestAccessControlAndValidation(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.Coins{})
	prepGrant(cur)
	id := CreateGrant(cross(cur), builder, "Ship the thing", "Two tranches", stdReviewers, 2, 48, 24*30, "Prototype:2000000;Launch:3000000")
	testing.SetOriginSend(chain.Coins{})
	// Only builder submits.
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.Coins{})
	expectPanic(t, "only the builder", func() {
		SubmitDeliverable(cross(cur), id, 0, "https://example.com/x", evidenceHash)
	})
	// Evidence must be https + sha256 hex.
	testing.SetRealm(testing.NewUserRealm(builder))
	testing.SetOriginSend(chain.Coins{})
	expectPanic(t, "https://", func() {
		SubmitDeliverable(cross(cur), id, 0, "http://example.com/x", evidenceHash)
	})
	testing.SetRealm(testing.NewUserRealm(builder))
	testing.SetOriginSend(chain.Coins{})
	expectPanic(t, "sha256", func() {
		SubmitDeliverable(cross(cur), id, 0, "https://example.com/x", "not-a-hash")
	})
	testing.SetRealm(testing.NewUserRealm(builder))
	testing.SetOriginSend(chain.Coins{})
	SubmitDeliverable(cross(cur), id, 0, "https://example.com/deliverable", evidenceHash)
	// Only reviewers vote; parties and outsiders cannot.
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.Coins{})
	expectPanic(t, "only a named reviewer", func() { Vote(cross(cur), id, 0, true, 100, "") })
	testing.SetRealm(testing.NewUserRealm(outsider))
	testing.SetOriginSend(chain.Coins{})
	expectPanic(t, "only a named reviewer", func() { Vote(cross(cur), id, 0, true, 100, "") })
	// Score ranges are enforced both ways.
	testing.SetRealm(testing.NewUserRealm(reviewer1))
	testing.SetOriginSend(chain.Coins{})
	expectPanic(t, "approval score", func() { Vote(cross(cur), id, 0, true, 0, "") })
	testing.SetRealm(testing.NewUserRealm(reviewer1))
	testing.SetOriginSend(chain.Coins{})
	expectPanic(t, "rejection score", func() { Vote(cross(cur), id, 0, false, 80, "") })
	testing.SetRealm(testing.NewUserRealm(reviewer1))
	testing.SetOriginSend(chain.Coins{})
	Vote(cross(cur), id, 0, true, 80, "ok")
	testing.SetRealm(testing.NewUserRealm(reviewer1))
	testing.SetOriginSend(chain.Coins{})
	expectPanic(t, "already voted", func() { Vote(cross(cur), id, 0, true, 80, "again") })
	// Note: attached-coin refusal on non-payable calls only triggers for
	// direct user calls, which a test closure cannot simulate (its
	// Previous() is not a user call, and coins attached by an intermediary
	// realm never land here anyway). That guard is exercised on chain via
	// the demo script instead.
	// Unknown grant / milestone.
	testing.SetRealm(testing.NewUserRealm(reviewer2))
	testing.SetOriginSend(chain.Coins{})
	expectPanic(t, "unknown grant", func() { Vote(cross(cur), 99, 0, true, 80, "") })
	testing.SetRealm(testing.NewUserRealm(reviewer2))
	testing.SetOriginSend(chain.Coins{})
	expectPanic(t, "out of range", func() { Vote(cross(cur), id, 9, true, 80, "") })
}

func TestDisputeGuards(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.Coins{})
	prepGrant(cur)
	id := CreateGrant(cross(cur), builder, "Ship the thing", "Two tranches", stdReviewers, 2, 48, 24*30, "Prototype:2000000;Launch:3000000")
	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(builder))
	testing.SetOriginSend(chain.Coins{})
	SubmitDeliverable(cross(cur), id, 0, "https://example.com/deliverable", evidenceHash)
	// Cannot dispute before approval.
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.Coins{})
	expectPanic(t, "only a settling milestone", func() { Dispute(cross(cur), id, 0, "too soon") })
	testing.SetRealm(testing.NewUserRealm(reviewer1))
	testing.SetOriginSend(chain.Coins{})
	Vote(cross(cur), id, 0, true, 90, "")
	testing.SetRealm(testing.NewUserRealm(reviewer2))
	testing.SetOriginSend(chain.Coins{})
	Vote(cross(cur), id, 0, true, 90, "")
	// Outsider cannot dispute.
	testing.SetRealm(testing.NewUserRealm(outsider))
	testing.SetOriginSend(chain.Coins{})
	expectPanic(t, "only the sponsor or builder", func() { Dispute(cross(cur), id, 0, "meddling") })
	// After the window, dispute is closed and release is the path.
	grants[0].Milestones[0].DisputeUntil = 1
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.Coins{})
	expectPanic(t, "dispute window has closed", func() { Dispute(cross(cur), id, 0, "late") })
}

func TestRenderAndReputation(cur realm, t *testing.T) {
	resetState()
	home := Render("")
	if !strings.Contains(home, "MilestoneVault") || !strings.Contains(home, "No grants yet") {
		t.Fatalf("empty home render missing expected content")
	}
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.Coins{})
	prepGrant(cur)
	id := CreateGrant(cross(cur), builder, "Ship the thing", "Two tranches", stdReviewers, 2, 48, 24*30, "Prototype:2000000;Launch:3000000")
	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(builder))
	testing.SetOriginSend(chain.Coins{})
	SubmitDeliverable(cross(cur), id, 0, "https://example.com/deliverable", evidenceHash)
	testing.SetRealm(testing.NewUserRealm(reviewer1))
	testing.SetOriginSend(chain.Coins{})
	Vote(cross(cur), id, 0, true, 100, "great | work")
	testing.SetRealm(testing.NewUserRealm(reviewer2))
	testing.SetOriginSend(chain.Coins{})
	Vote(cross(cur), id, 0, true, 100, "ship")
	grants[0].Milestones[0].DisputeUntil = 1
	testing.SetRealm(testing.NewUserRealm(outsider))
	testing.SetOriginSend(chain.Coins{})
	Release(cross(cur), id, 0)

	home = Render("")
	for _, want := range []string{"Grant #1", "Builder reputation", "100/100", "Escrow audit"} {
		if !strings.Contains(home, want) {
			t.Fatalf("home render missing %q", want)
		}
	}
	detail := Render("grant/1")
	for _, want := range []string{"Milestone 0", "released", evidenceHash, "great \\| work"} {
		if !strings.Contains(detail, want) {
			t.Fatalf("grant render missing %q", want)
		}
	}
	who := Render("who/" + string(builder))
	if !strings.Contains(who, "builder score 100/100") {
		t.Fatalf("who render missing reputation line: %s", who)
	}
	if !strings.Contains(Render("grant/42"), "does not exist") {
		t.Fatalf("unknown grant render wrong")
	}
	line, score := Reputation(outsider)
	if score != 0 || !strings.Contains(line, "no MilestoneVault history") {
		t.Fatalf("unknown address reputation wrong: %s %d", line, score)
	}
}

func TestEscrowInvariantAcrossGrants(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.Coins{})
	prepGrant(cur)
	id1 := CreateGrant(cross(cur), builder, "Ship the thing", "Two tranches", stdReviewers, 2, 48, 24*30, "Prototype:2000000;Launch:3000000")
	testing.SetOriginSend(chain.Coins{})
	// Second grant, different shape: 1 milestone, quorum 1, no dispute wait.
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.Coins{{Denom: Denom, Amount: 1000000}})
	fundVault(cur, 1000000)
	id2 := CreateGrant(cross(cur), builder, "Quick fix", "",
		string(reviewer1), 1, 0, 100, "Fix:1000000")
	testing.SetOriginSend(chain.Coins{})
	if EscrowLocked() != 6000000 {
		t.Fatalf("expected 6 GNOT locked across grants, got %d", EscrowLocked())
	}
	testing.SetRealm(testing.NewUserRealm(builder))
	testing.SetOriginSend(chain.Coins{})
	SubmitDeliverable(cross(cur), id2, 0, "https://example.com/deliverable", evidenceHash)
	testing.SetRealm(testing.NewUserRealm(reviewer1))
	testing.SetOriginSend(chain.Coins{})
	Vote(cross(cur), id2, 0, true, 50, "half done")
	// disputeHours=0: window already closed next second; force it.
	grants[1].Milestones[0].DisputeUntil = 1
	testing.SetRealm(testing.NewUserRealm(outsider))
	testing.SetOriginSend(chain.Coins{})
	paidB, paidS := Release(cross(cur), id2, 0)
	if paidB != 500000 || paidS != 500000 {
		t.Fatalf("50%% split wrong: %d/%d", paidB, paidS)
	}
	// Cancel grant 1: both milestones open, full refund.
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.Coins{})
	if refund := CancelGrant(cross(cur), id1); refund != 5000000 {
		t.Fatalf("expected 5 GNOT refund, got %d", refund)
	}
	if EscrowLocked() != 0 {
		t.Fatalf("escrow must be empty at the end, got %d", EscrowLocked())
	}
	l, r, back := Totals()
	if l != 0 || r != 500000 || back != 5500000 {
		t.Fatalf("lifetime totals wrong: locked=%d released=%d refunded=%d", l, r, back)
	}
}
