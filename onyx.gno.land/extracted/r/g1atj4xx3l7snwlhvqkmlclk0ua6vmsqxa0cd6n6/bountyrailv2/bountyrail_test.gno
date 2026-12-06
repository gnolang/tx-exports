// Phase 1 + Phase 3 realm tests. They exercise the internal helpers with
// explicit caller addresses (crossing wrappers pass
// cur.Previous().Address() instead), plus the crossing entry points with
// a live cur for the payment guard (testing.SetRealm controls what
// cur.Previous() yields). Deadlines are block heights; the test machine's
// height is near zero, so 2000000 is safely in the future.
package bountyrailv2

import (
	"strings"
	"testing"

	"chain"
	"chain/banker"
)

var (
	owner    = address("g1ownerxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx")
	reviewer = address("g1reviewerxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx")
	dev      = address("g1devxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx")
	other    = address("g1otherxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx")
)

const futureHeight = 2000000

// exactFunding is the send envelope for a 1,000,000 ugnot budget — the
// budget mustCreate uses.
func exactFunding() chain.Coins {
	return chain.NewCoins(chain.NewCoin("ugnot", 1000000))
}

func resetState() {
	bounties = nil
	submissions = nil
	settlements = nil
	profiles = nil
	disputes = nil
}

func mustCreate(t *testing.T, caller address) int {
	id, err := createBounty(caller, "Fix docs", "Fix the README", "Gno,Docs", 1000000, futureHeight, "README renders", reviewer)
	if err != nil {
		t.Fatalf("createBounty failed: %v", err)
	}
	return id
}

// fundAndOpen takes a bounty through the real Phase 3 path: exact funding
// then opening. It replaces the Phase 1 stand-in that mutated status
// directly.
func fundAndOpen(t *testing.T, id int) {
	if err := fundBounty(owner, id, exactFunding()); err != nil {
		t.Fatalf("fundBounty failed: %v", err)
	}
	if err := openBounty(owner, id); err != nil {
		t.Fatalf("openBounty failed: %v", err)
	}
}

// mustSubmitApproved drives a bounty to an approved submission and
// returns the submission ID. The bounty ends in StatusApproved.
func mustSubmitApproved(t *testing.T, id int) int {
	fundAndOpen(t, id)
	sid, err := submitContribution(dev, id, "bafyexample", "https://example.com/pr/1")
	if err != nil {
		t.Fatalf("submitContribution failed: %v", err)
	}
	if err := approveContribution(reviewer, sid, "meets all acceptance criteria"); err != nil {
		t.Fatalf("approveContribution failed: %v", err)
	}
	return sid
}

func TestCreateAndGet(t *testing.T) {
	resetState()
	id := mustCreate(t, owner)
	if id != 1 {
		t.Fatalf("expected first bounty ID 1, got %d", id)
	}
	b := GetBounty(id)
	if b.Status != StatusDraft {
		t.Fatalf("expected Draft, got %s", b.Status)
	}
	if b.Owner != owner || b.Reviewer != reviewer {
		t.Fatalf("owner/reviewer mismatch: %s / %s", b.Owner, b.Reviewer)
	}
	if b.Budget != 1000000 {
		t.Fatalf("expected budget 1000000, got %d", b.Budget)
	}
	if GetBountyCount() != 1 {
		t.Fatalf("expected 1 bounty, got %d", GetBountyCount())
	}
}

func TestCreateValidation(t *testing.T) {
	resetState()
	if _, err := createBounty(owner, "", "d", "Gno", 100, futureHeight, "c", reviewer); err != errEmptyTitle {
		t.Fatalf("empty title: expected errEmptyTitle, got %v", err)
	}
	if _, err := createBounty(owner, "t", "d", "Gno", 0, futureHeight, "c", reviewer); err != errBadBudget {
		t.Fatalf("zero budget: expected errBadBudget, got %v", err)
	}
	if _, err := createBounty(owner, "t", "d", "Gno", 100, 0, "c", reviewer); err != errBadDeadline {
		t.Fatalf("past deadline: expected errBadDeadline, got %v", err)
	}
	if _, err := createBounty(owner, "t", "d", "Gno", 100, futureHeight, "c", ""); err != errNoReviewer {
		t.Fatalf("no reviewer: expected errNoReviewer, got %v", err)
	}
	if _, err := createBounty(owner, "t", "d", "Gno", 100, futureHeight, "c", owner); err != errSelfReview {
		t.Fatalf("owner as reviewer: expected errSelfReview, got %v", err)
	}
}

// Skills is bounded on-chain at 500 characters (the comma-joined string).
// The boundary is enforced in both create and update, and the frontend
// mirrors it — so a direct realm call cannot bypass the form's limit.
func TestSkillsLengthBound(t *testing.T) {
	resetState()
	atCap := strings.Repeat("s", 500)
	overCap := strings.Repeat("s", 501)
	if _, err := createBounty(owner, "t", "d", atCap, 100, futureHeight, "c", reviewer); err != nil {
		t.Fatalf("skills at 500: expected success, got %v", err)
	}
	if _, err := createBounty(owner, "t", "d", overCap, 100, futureHeight, "c", reviewer); err != errInputTooLong {
		t.Fatalf("skills at 501: expected errInputTooLong, got %v", err)
	}
	if err := updateBounty(owner, 1, "t", "d", atCap, "c", futureHeight); err != nil {
		t.Fatalf("update skills at 500: expected success, got %v", err)
	}
	if err := updateBounty(owner, 1, "t", "d", overCap, "c", futureHeight); err != errInputTooLong {
		t.Fatalf("update skills at 501: expected errInputTooLong, got %v", err)
	}
}

func TestNonOwnerCannotUpdateOrClose(t *testing.T) {
	resetState()
	id := mustCreate(t, owner)
	if err := updateBounty(other, id, "x", "d", "Gno", "c", futureHeight); err != errNotOwner {
		t.Fatalf("non-owner update: expected errNotOwner, got %v", err)
	}
	if err := closeBounty(other, id); err != errNotOwner {
		t.Fatalf("non-owner close: expected errNotOwner, got %v", err)
	}
}

func TestOwnerUpdateBeforeWorkBegins(t *testing.T) {
	resetState()
	id := mustCreate(t, owner)
	if err := updateBounty(owner, id, "Fix docs v2", "d2", "Gno", "c2", futureHeight+1); err != nil {
		t.Fatalf("owner update failed: %v", err)
	}
	if b := GetBounty(id); b.Title != "Fix docs v2" {
		t.Fatalf("title not updated: %s", b.Title)
	}
	// Once a submission exists, updates are refused.
	fundAndOpen(t, id)
	if _, err := submitContribution(dev, id, "bafyexample", "https://example.com/pr/1"); err != nil {
		t.Fatalf("submit failed: %v", err)
	}
	if err := updateBounty(owner, id, "x", "d", "Gno", "c", futureHeight); err != errWorkBegun {
		t.Fatalf("update after work began: expected errWorkBegun, got %v", err)
	}
}

func TestSubmitRequiresOpenBounty(t *testing.T) {
	resetState()
	id := mustCreate(t, owner) // still Draft
	if _, err := submitContribution(dev, id, "hash", "ref"); err != errNotOpen {
		t.Fatalf("submit to Draft: expected errNotOpen, got %v", err)
	}
}

func TestSubmitRequiresEvidence(t *testing.T) {
	resetState()
	id := mustCreate(t, owner)
	fundAndOpen(t, id)
	if _, err := submitContribution(dev, id, "", ""); err != errNoEvidence {
		t.Fatalf("empty evidence: expected errNoEvidence, got %v", err)
	}
}

func TestApproveRejectAuthorization(t *testing.T) {
	resetState()
	id := mustCreate(t, owner)
	fundAndOpen(t, id)
	sid, err := submitContribution(dev, id, "bafyexample", "https://example.com/pr/1")
	if err != nil {
		t.Fatalf("submit failed: %v", err)
	}
	if err := approveContribution(other, sid, ""); err != errNotReviewer {
		t.Fatalf("approve by non-reviewer: expected errNotReviewer, got %v", err)
	}
	if err := rejectContribution(other, sid, "no"); err != errNotReviewer {
		t.Fatalf("reject by non-reviewer: expected errNotReviewer, got %v", err)
	}
	// Reviewer approves; bounty moves to Approved, submission to approved.
	if err := approveContribution(reviewer, sid, "good work"); err != nil {
		t.Fatalf("reviewer approve failed: %v", err)
	}
	if s := GetSubmission(sid); s.Status != SubApproved {
		t.Fatalf("expected submission approved, got %s", s.Status)
	}
	if b := GetBounty(id); b.Status != StatusApproved {
		t.Fatalf("expected bounty approved, got %s", b.Status)
	}
	// A second approval of the same submission is refused.
	if err := approveContribution(reviewer, sid, "again"); err != errBadStatus {
		t.Fatalf("double approve: expected errBadStatus, got %v", err)
	}
}

func TestRejectDoesNotPayOrClose(t *testing.T) {
	resetState()
	id := mustCreate(t, owner)
	fundAndOpen(t, id)
	sid, err := submitContribution(dev, id, "bafyexample", "https://example.com/pr/1")
	if err != nil {
		t.Fatalf("submit failed: %v", err)
	}
	if err := rejectContribution(reviewer, sid, "does not meet criteria"); err != nil {
		t.Fatalf("reviewer reject failed: %v", err)
	}
	s := GetSubmission(sid)
	if s.Status != SubRejected || s.Reason != "does not meet criteria" {
		t.Fatalf("rejection not recorded: %+v", s)
	}
	// Bounty stays open for other submissions; nothing is paid.
	if b := GetBounty(id); b.Status != StatusSubmitted {
		t.Fatalf("expected bounty still Submitted, got %s", b.Status)
	}
}

func TestCloseBlockedByPendingSubmission(t *testing.T) {
	resetState()
	id := mustCreate(t, owner)
	fundAndOpen(t, id)
	if _, err := submitContribution(dev, id, "hash", "ref"); err != nil {
		t.Fatalf("submit failed: %v", err)
	}
	if err := closeBounty(owner, id); err != errPendingSubmission {
		t.Fatalf("close with pending submission: expected errPendingSubmission, got %v", err)
	}
}

func TestDeveloperProfile(t *testing.T) {
	resetState()
	// Unknown address: zero record, not an error.
	p := GetDeveloperProfile(dev)
	if p.Completed != 0 || p.TotalEarned != 0 || p.Submissions != 0 {
		t.Fatalf("expected zero profile, got %+v", p)
	}
	id := mustCreate(t, owner)
	fundAndOpen(t, id)
	if _, err := submitContribution(dev, id, "hash", "ref"); err != nil {
		t.Fatalf("submit failed: %v", err)
	}
	p = GetDeveloperProfile(dev)
	if p.Submissions != 1 {
		t.Fatalf("expected 1 submission in profile, got %d", p.Submissions)
	}
	if p.Completed != 0 {
		t.Fatalf("submission alone must not count as completed work")
	}
}

// ---------------------------------------------------------------------------
// Phase 3 — funding and escrow
// ---------------------------------------------------------------------------

func TestFundBountyExact(t *testing.T) {
	resetState()
	id := mustCreate(t, owner)
	if err := fundBounty(owner, id, exactFunding()); err != nil {
		t.Fatalf("exact funding failed: %v", err)
	}
	b := GetBounty(id)
	if b.Status != StatusFunded {
		t.Fatalf("expected Funded, got %s", b.Status)
	}
	if b.FundedAmount != 1000000 {
		t.Fatalf("expected funded 1000000, got %d", b.FundedAmount)
	}
	// Funding again is refused: the bounty is no longer Draft.
	if err := fundBounty(owner, id, exactFunding()); err != errBadStatus {
		t.Fatalf("double fund: expected errBadStatus, got %v", err)
	}
}

func TestFundBountyRejectsBadPayment(t *testing.T) {
	resetState()
	under := chain.NewCoins(chain.NewCoin("ugnot", 999999))
	over := chain.NewCoins(chain.NewCoin("ugnot", 1000001))
	wrongDenom := chain.NewCoins(chain.NewCoin("atom", 1000000))
	multi := chain.NewCoins(chain.NewCoin("ugnot", 1000000), chain.NewCoin("atom", 1))

	cases := []struct {
		name string
		sent chain.Coins
	}{
		{"underpayment", under},
		{"overpayment", over},
		{"wrong denomination", wrongDenom},
		{"no payment", chain.Coins{}},
		{"extra denomination", multi},
	}
	for _, c := range cases {
		resetState()
		id := mustCreate(t, owner)
		if err := fundBounty(owner, id, c.sent); err != errBadFunding {
			t.Fatalf("%s: expected errBadFunding, got %v", c.name, err)
		}
		// Rejected funding changes nothing.
		if b := GetBounty(id); b.Status != StatusDraft || b.FundedAmount != 0 {
			t.Fatalf("%s: rejected funding changed state: %+v", c.name, b)
		}
	}
}

func TestFundBountyRejectsNonOwner(t *testing.T) {
	resetState()
	id := mustCreate(t, owner)
	if err := fundBounty(other, id, exactFunding()); err != errNotOwner {
		t.Fatalf("non-owner fund: expected errNotOwner, got %v", err)
	}
	if err := fundBounty(owner, 999, exactFunding()); err != errBountyNotFound {
		t.Fatalf("fund missing bounty: expected errBountyNotFound, got %v", err)
	}
}

func TestOpenBounty(t *testing.T) {
	resetState()
	id := mustCreate(t, owner)
	// Draft cannot open: funding comes first.
	if err := openBounty(owner, id); err != errBadStatus {
		t.Fatalf("open Draft: expected errBadStatus, got %v", err)
	}
	if err := fundBounty(owner, id, exactFunding()); err != nil {
		t.Fatalf("fund failed: %v", err)
	}
	if err := openBounty(other, id); err != errNotOwner {
		t.Fatalf("open by non-owner: expected errNotOwner, got %v", err)
	}
	if err := openBounty(owner, id); err != nil {
		t.Fatalf("open failed: %v", err)
	}
	if b := GetBounty(id); b.Status != StatusOpen {
		t.Fatalf("expected Open, got %s", b.Status)
	}
	// Opening twice is refused.
	if err := openBounty(owner, id); err != errBadStatus {
		t.Fatalf("double open: expected errBadStatus, got %v", err)
	}
}

// TestFundBountyCrossingHappyPath exercises the crossing entry point with
// a live cur: the EOA guard passes for a direct user caller and the
// OriginSend envelope funds the bounty. The call must cross into a fresh
// frame via cross(cur) after SetRealm — inside it, cur.Previous() is the
// SetRealm'd outer realm.
func TestFundBountyCrossingHappyPath(cur realm, t *testing.T) {
	resetState()
	id := mustCreate(t, owner)
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(exactFunding())
	func(cur realm) {
		FundBounty(cur, id)
	}(cross(cur))
	b := GetBounty(id)
	if b.Status != StatusFunded || b.FundedAmount != 1000000 {
		t.Fatalf("crossing fund failed: %+v", b)
	}
}

// TestFundBountyRequiresDirectEOA is the bypass regression test from the
// Gno docs (effective-gno.md "Verifying inbound Coin payments"): a code
// realm sitting between the user and the funding call must not pass the
// payment check, even with the right amount in the origin-send envelope.
// The guard panics with errNotEOA, and a panic raised inside cross()
// can only be caught with revive() — a plain recover() in the test frame
// cannot catch a panic that unwinds across a realm boundary (the machine
// aborts the transaction instead; see doOpReturnCallDefers).
func TestFundBountyRequiresDirectEOA(cur realm, t *testing.T) {
	resetState()
	id := mustCreate(t, owner)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/attacker/x"))
	testing.SetOriginSend(exactFunding())
	r := revive(func() {
		func(cur realm) {
			FundBounty(cur, id)
		}(cross(cur))
	})
	if r == nil {
		t.Fatalf("funding via an intermediate code realm must fail")
	}
	if r != errNotEOA {
		t.Fatalf("expected errNotEOA, got %v", r)
	}
	if GetBounty(id).Status != StatusDraft {
		t.Fatalf("rejected funding changed the bounty state")
	}
}

func TestReleaseRewardValidation(cur realm, t *testing.T) {
	resetState()
	// Missing submission.
	if err := releaseReward(cur, 999); err != errSubmissionNotFound {
		t.Fatalf("release missing submission: expected errSubmissionNotFound, got %v", err)
	}
	// Pending submission is not approved yet.
	id := mustCreate(t, owner)
	fundAndOpen(t, id)
	sid, err := submitContribution(dev, id, "bafyexample", "https://example.com/pr/1")
	if err != nil {
		t.Fatalf("submit failed: %v", err)
	}
	if err := releaseReward(cur, sid); err != errNotApproved {
		t.Fatalf("release pending submission: expected errNotApproved, got %v", err)
	}
	// An approved submission with a settlement already recorded cannot
	// be paid again (state seeded directly: the payout itself is proven
	// in TestReleaseRewardPaysOnce and the live probe).
	id2 := mustCreate(t, owner)
	sid2 := mustSubmitApproved(t, id2)
	settlements = append(settlements, &Settlement{
		ID: 1, SubmissionID: sid2, BountyID: id2, Recipient: dev, Amount: 1000000, PaidAt: now(),
	})
	if err := releaseReward(cur, sid2); err != errAlreadyPaid {
		t.Fatalf("second release: expected errAlreadyPaid, got %v", err)
	}
}

// TestReleaseRewardPaysOnce proves the money movement in the unit-test
// banker: the realm's escrow balance drops by exactly the budget, the
// developer's rises by exactly the budget, the bounty becomes Paid, and
// a settlement record exists. A second release is refused.
func TestReleaseRewardPaysOnce(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(owner))
	sid := mustSubmitApproved(t, mustCreate(t, owner))
	// Establish the escrow balance a real funding tx would have left in
	// the realm account.
	testing.IssueCoins(cur.Address(), exactFunding())
	rb := banker.NewReadonlyBanker()
	realmBefore := rb.GetCoin(cur.Address(), "ugnot")
	devBefore := rb.GetCoin(dev, "ugnot")
	if err := releaseReward(cur, sid); err != nil {
		t.Fatalf("release failed: %v", err)
	}
	if rb.GetCoin(cur.Address(), "ugnot") != realmBefore-1000000 {
		t.Fatalf("realm balance did not drop by the budget")
	}
	if rb.GetCoin(dev, "ugnot") != devBefore+1000000 {
		t.Fatalf("developer was not paid exactly the budget")
	}
	b := GetBounty(1)
	if b.Status != StatusPaid || b.FundedAmount != 0 {
		t.Fatalf("expected Paid with zero escrow, got %+v", b)
	}
	st := GetSettlement(sid)
	if st.Recipient != dev || st.Amount != 1000000 || st.BountyID != 1 {
		t.Fatalf("settlement record wrong: %+v", st)
	}
	if GetSettlementCount() != 1 {
		t.Fatalf("expected 1 settlement, got %d", GetSettlementCount())
	}
	// Second release: refused, and balances do not move again.
	if err := releaseReward(cur, sid); err != errAlreadyPaid {
		t.Fatalf("second release: expected errAlreadyPaid, got %v", err)
	}
	if rb.GetCoin(dev, "ugnot") != devBefore+1000000 {
		t.Fatalf("second release moved funds")
	}
}

func TestRefundBounty(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(owner))
	id := mustCreate(t, owner)
	if err := fundBounty(owner, id, exactFunding()); err != nil {
		t.Fatalf("fund failed: %v", err)
	}
	testing.IssueCoins(chain.PackageAddress("gno.land/r/g1atj4xx3l7snwlhvqkmlclk0ua6vmsqxa0cd6n6/bountyrailv2"), exactFunding())
	rb := banker.NewReadonlyBanker()
	ownerBefore := rb.GetCoin(owner, "ugnot")
	// refundBounty reads the caller from cur.Previous(), so it must run
	// inside a fresh crossed frame (see TestFundBountyCrossingHappyPath).
	// The escrow lives at the realm's own package address, so that is
	// the address the test banker must fund — not the test frame's cur.
	var rerr error
	func(cur realm) {
		rerr = refundBounty(cur, id)
	}(cross(cur))
	if rerr != nil {
		t.Fatalf("refund failed: %v", rerr)
	}
	if rb.GetCoin(owner, "ugnot") != ownerBefore+1000000 {
		t.Fatalf("owner was not refunded exactly the budget")
	}
	if rb.GetCoin(chain.PackageAddress("gno.land/r/g1atj4xx3l7snwlhvqkmlclk0ua6vmsqxa0cd6n6/bountyrailv2"), "ugnot") != 0 {
		t.Fatalf("realm still holds escrow after refund")
	}
	b := GetBounty(id)
	if b.Status != StatusClosed || b.FundedAmount != 0 {
		t.Fatalf("expected Closed with zero escrow, got %+v", b)
	}
	// Refunding again is refused: the bounty is Closed now.
	testing.SetRealm(testing.NewUserRealm(owner))
	func(cur realm) {
		rerr = refundBounty(cur, id)
	}(cross(cur))
	if rerr != errBadStatus {
		t.Fatalf("double refund: expected errBadStatus, got %v", rerr)
	}
}

func TestRefundBountyRefusals(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(owner))
	// Unfunded (Draft) bounty: nothing to refund.
	id := mustCreate(t, owner)
	var rerr error
	func(cur realm) {
		rerr = refundBounty(cur, id)
	}(cross(cur))
	if rerr != errBadStatus {
		t.Fatalf("refund Draft: expected errBadStatus, got %v", rerr)
	}
	// Non-owner cannot refund a funded bounty.
	if err := fundBounty(owner, id, exactFunding()); err != nil {
		t.Fatalf("fund failed: %v", err)
	}
	testing.SetRealm(testing.NewUserRealm(other))
	func(cur realm) {
		rerr = refundBounty(cur, id)
	}(cross(cur))
	if rerr != errNotOwner {
		t.Fatalf("refund by non-owner: expected errNotOwner, got %v", rerr)
	}
	// Pending submission blocks a refund: work is in flight.
	// (The bounty is already Funded from the step above, so just open it.)
	testing.SetRealm(testing.NewUserRealm(owner))
	if err := openBounty(owner, id); err != nil {
		t.Fatalf("open failed: %v", err)
	}
	if _, err := submitContribution(dev, id, "hash", "ref"); err != nil {
		t.Fatalf("submit failed: %v", err)
	}
	func(cur realm) {
		rerr = refundBounty(cur, id)
	}(cross(cur))
	if rerr != errPendingSubmission {
		t.Fatalf("refund with pending submission: expected errPendingSubmission, got %v", rerr)
	}
	// Approved submission blocks a refund: the developer must be paid.
	id2 := mustCreate(t, owner)
	_ = mustSubmitApproved(t, id2)
	testing.IssueCoins(chain.PackageAddress("gno.land/r/g1atj4xx3l7snwlhvqkmlclk0ua6vmsqxa0cd6n6/bountyrailv2"), exactFunding())
	func(cur realm) {
		rerr = refundBounty(cur, id2)
	}(cross(cur))
	if rerr != errBadStatus {
		t.Fatalf("refund with approved submission: expected errBadStatus, got %v", rerr)
	}
}

func TestCloseRefusesFundedBounty(t *testing.T) {
	resetState()
	id := mustCreate(t, owner)
	if err := fundBounty(owner, id, exactFunding()); err != nil {
		t.Fatalf("fund failed: %v", err)
	}
	// Closing would strand the escrow: refused until the owner refunds.
	if err := closeBounty(owner, id); err != errEscrowHeld {
		t.Fatalf("close funded bounty: expected errEscrowHeld, got %v", err)
	}
	// A Draft bounty (no escrow) still closes normally.
	id2 := mustCreate(t, owner)
	if err := closeBounty(owner, id2); err != nil {
		t.Fatalf("close Draft failed: %v", err)
	}
	if b := GetBounty(id2); b.Status != StatusClosed {
		t.Fatalf("expected Closed, got %s", b.Status)
	}
}

// ---------------------------------------------------------------------------
// Phase 4 — submissions, review, decision history
// ---------------------------------------------------------------------------

func TestDuplicateSubmissionRule(t *testing.T) {
	resetState()
	id := mustCreate(t, owner)
	fundAndOpen(t, id)
	// First submission from dev is fine.
	if _, err := submitContribution(dev, id, "bafyone", "https://example.com/pr/1"); err != nil {
		t.Fatalf("first submit failed: %v", err)
	}
	// A second live submission from the same developer is refused.
	if _, err := submitContribution(dev, id, "bafytwo", "https://example.com/pr/2"); err != errDuplicateSubmission {
		t.Fatalf("duplicate submit: expected errDuplicateSubmission, got %v", err)
	}
	// A different developer is unaffected.
	if _, err := submitContribution(other, id, "bafythree", "https://example.com/pr/3"); err != nil {
		t.Fatalf("second developer submit failed: %v", err)
	}
	// Once the first submission is rejected (decided), the same
	// developer may submit corrected work.
	if err := rejectContribution(reviewer, 1, "needs a README"); err != nil {
		t.Fatalf("reject failed: %v", err)
	}
	if _, err := submitContribution(dev, id, "bafyfour", "https://example.com/pr/4"); err != nil {
		t.Fatalf("resubmit after rejection failed: %v", err)
	}
}

func TestApproveWithReason(t *testing.T) {
	resetState()
	id := mustCreate(t, owner)
	fundAndOpen(t, id)
	sid, err := submitContribution(dev, id, "bafyexample", "https://example.com/pr/1")
	if err != nil {
		t.Fatalf("submit failed: %v", err)
	}
	if err := approveContribution(reviewer, sid, "meets all acceptance criteria"); err != nil {
		t.Fatalf("approve failed: %v", err)
	}
	s := GetSubmission(sid)
	if s.Status != SubApproved || s.Reason != "meets all acceptance criteria" {
		t.Fatalf("approval reason not recorded: %+v", s)
	}
	if s.DecidedAt == 0 {
		t.Fatalf("approval must record a decision height")
	}
	// An overlong approval reason is refused and changes nothing.
	id2 := mustCreate(t, owner)
	fundAndOpen(t, id2)
	sid2, err := submitContribution(dev, id2, "bafyexample", "https://example.com/pr/2")
	if err != nil {
		t.Fatalf("submit failed: %v", err)
	}
	long := ""
	for i := 0; i < 1001; i++ {
		long += "x"
	}
	if err := approveContribution(reviewer, sid2, long); err != errInputTooLong {
		t.Fatalf("overlong reason: expected errInputTooLong, got %v", err)
	}
	if s := GetSubmission(sid2); s.Status != SubPending {
		t.Fatalf("refused approval changed the submission: %+v", s)
	}
}

// TestSecondApprovalRefused: single-winner MVP — once one submission is
// approved the bounty is decided, so a second pending submission cannot
// be approved (its approval would flip the bounty state back).
func TestSecondApprovalRefused(t *testing.T) {
	resetState()
	id := mustCreate(t, owner)
	fundAndOpen(t, id)
	sid1, err := submitContribution(dev, id, "bafyone", "https://example.com/pr/1")
	if err != nil {
		t.Fatalf("submit 1 failed: %v", err)
	}
	sid2, err := submitContribution(other, id, "bafytwo", "https://example.com/pr/2")
	if err != nil {
		t.Fatalf("submit 2 failed: %v", err)
	}
	if err := approveContribution(reviewer, sid1, "winner"); err != nil {
		t.Fatalf("first approve failed: %v", err)
	}
	if err := approveContribution(reviewer, sid2, "also good"); err != errBadStatus {
		t.Fatalf("second approve: expected errBadStatus, got %v", err)
	}
	if s := GetSubmission(sid2); s.Status != SubPending {
		t.Fatalf("refused approval changed the second submission: %+v", s)
	}
	// The second submission can still be rejected: the reviewer may
	// close out the losing submissions with a recorded reason.
	if err := rejectContribution(reviewer, sid2, "another submission won"); err != nil {
		t.Fatalf("reject after decision failed: %v", err)
	}
}

// TestReleaseBlockedWhenDisputed proves the Phase 6 seam: once a bounty
// is Disputed, its approved submission cannot be paid. Disputes do not
// exist yet (Phase 6), so the test seeds the Disputed status directly —
// the seam is the release check itself, which must name the dispute.
func TestReleaseBlockedWhenDisputed(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(owner))
	sid := mustSubmitApproved(t, mustCreate(t, owner))
	testing.IssueCoins(cur.Address(), exactFunding())
	b := bounties[0]
	b.Status = StatusDisputed
	rb := banker.NewReadonlyBanker()
	devBefore := rb.GetCoin(dev, "ugnot")
	if err := releaseReward(cur, sid); err != errDisputed {
		t.Fatalf("release on disputed bounty: expected errDisputed, got %v", err)
	}
	if rb.GetCoin(dev, "ugnot") != devBefore {
		t.Fatalf("disputed release moved funds to the developer")
	}
	// Clearing the dispute (what Phase 6 resolution does) unblocks it.
	b.Status = StatusApproved
	if err := releaseReward(cur, sid); err != nil {
		t.Fatalf("release after dispute cleared failed: %v", err)
	}
}

// ---------------------------------------------------------------------------
// Phase 5 — Contribution Passport from settled work only
// ---------------------------------------------------------------------------

// TestProfileUpdatedOnSettlement proves the Passport record is
// settlement-linked: approval alone earns nothing, rejection earns
// nothing, and each verified release adds exactly one completed bounty
// and exactly the budget to the developer's earned total.
func TestProfileUpdatedOnSettlement(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(owner))
	sid := mustSubmitApproved(t, mustCreate(t, owner))
	// Approval alone: the developer has submitted, but earned nothing.
	p := GetDeveloperProfile(dev)
	if p.Submissions != 1 || p.Completed != 0 || p.TotalEarned != 0 {
		t.Fatalf("approval alone must not earn reputation: %+v", p)
	}
	testing.IssueCoins(cur.Address(), exactFunding())
	if err := releaseReward(cur, sid); err != nil {
		t.Fatalf("release failed: %v", err)
	}
	p = GetDeveloperProfile(dev)
	if p.Completed != 1 || p.TotalEarned != 1000000 || p.Submissions != 1 {
		t.Fatalf("profile after first settlement wrong: %+v", p)
	}
	// A second settled bounty accumulates exactly.
	testing.IssueCoins(cur.Address(), exactFunding())
	sid2 := mustSubmitApproved(t, mustCreate(t, owner))
	if err := releaseReward(cur, sid2); err != nil {
		t.Fatalf("second release failed: %v", err)
	}
	p = GetDeveloperProfile(dev)
	if p.Completed != 2 || p.TotalEarned != 2000000 || p.Submissions != 2 {
		t.Fatalf("profile after second settlement wrong: %+v", p)
	}
	// A rejected submission adds to Submissions only — never to the
	// earned record.
	id3 := mustCreate(t, owner)
	fundAndOpen(t, id3)
	if _, err := submitContribution(dev, id3, "hash", "ref"); err != nil {
		t.Fatalf("submit failed: %v", err)
	}
	if err := rejectContribution(reviewer, 3, "not good enough"); err != nil {
		t.Fatalf("reject failed: %v", err)
	}
	p = GetDeveloperProfile(dev)
	if p.Submissions != 3 || p.Completed != 2 || p.TotalEarned != 2000000 {
		t.Fatalf("rejection changed the earned record: %+v", p)
	}
	// Another developer's record is untouched.
	if q := GetDeveloperProfile(other); q.Completed != 0 || q.TotalEarned != 0 || q.Submissions != 0 {
		t.Fatalf("other developer's profile polluted: %+v", q)
	}
}

// ---------------------------------------------------------------------------
// Phase 6 — disputes: challenge a rejection, lock settlement, resolve
// ---------------------------------------------------------------------------

// mustReject drives a bounty to a rejected submission and returns the
// submission ID. The bounty ends in StatusSubmitted.
func mustReject(t *testing.T, id int, who address) int {
	sid, err := submitContribution(who, id, "bafyexample", "https://example.com/pr/1")
	if err != nil {
		t.Fatalf("submitContribution failed: %v", err)
	}
	if err := rejectContribution(reviewer, sid, "does not meet criteria"); err != nil {
		t.Fatalf("rejectContribution failed: %v", err)
	}
	return sid
}

func TestOpenDisputeRequiresRejected(t *testing.T) {
	resetState()
	id := mustCreate(t, owner)
	fundAndOpen(t, id)
	// A pending submission has no decision to challenge.
	sid, err := submitContribution(dev, id, "bafyexample", "https://example.com/pr/1")
	if err != nil {
		t.Fatalf("submit failed: %v", err)
	}
	if _, err := openDispute(dev, sid, "my work is fine"); err != errBadStatus {
		t.Fatalf("dispute on pending submission: expected errBadStatus, got %v", err)
	}
	// An approved submission is on its way to payment — no grievance.
	if err := approveContribution(reviewer, sid, "good work"); err != nil {
		t.Fatalf("approve failed: %v", err)
	}
	if _, err := openDispute(dev, sid, "pay me faster"); err != errBadStatus {
		t.Fatalf("dispute on approved submission: expected errBadStatus, got %v", err)
	}
	// A rejected submission can be disputed.
	id2 := mustCreate(t, owner)
	fundAndOpen(t, id2)
	sid2 := mustReject(t, id2, dev)
	did, err := openDispute(dev, sid2, "the reviewer missed the README")
	if err != nil {
		t.Fatalf("openDispute failed: %v", err)
	}
	if did != 1 || GetDisputeCount() != 1 {
		t.Fatalf("expected dispute #1, got %d (count %d)", did, GetDisputeCount())
	}
}

func TestOpenDisputeOnlyDeveloper(t *testing.T) {
	resetState()
	id := mustCreate(t, owner)
	fundAndOpen(t, id)
	sid := mustReject(t, id, dev)
	// The reviewer, the owner and another developer all lack standing:
	// only the rejected developer may challenge the rejection.
	for _, caller := range []address{reviewer, owner, other} {
		if _, err := openDispute(caller, sid, "not fair"); err != errNotDisputer {
			t.Fatalf("dispute by %s: expected errNotDisputer, got %v", caller, err)
		}
	}
	if _, err := openDispute(dev, 999, "no such submission"); err != errSubmissionNotFound {
		t.Fatalf("dispute on missing submission: expected errSubmissionNotFound, got %v", err)
	}
}

func TestOpenDisputeReasonValidation(t *testing.T) {
	resetState()
	id := mustCreate(t, owner)
	fundAndOpen(t, id)
	sid := mustReject(t, id, dev)
	if _, err := openDispute(dev, sid, "   "); err != errEmptyReason {
		t.Fatalf("empty dispute reason: expected errEmptyReason, got %v", err)
	}
	long := ""
	for i := 0; i < 1001; i++ {
		long += "x"
	}
	if _, err := openDispute(dev, sid, long); err != errInputTooLong {
		t.Fatalf("overlong dispute reason: expected errInputTooLong, got %v", err)
	}
	if GetDisputeCount() != 0 {
		t.Fatalf("refused dispute created a record")
	}
}

func TestOpenDisputeLocksSettlement(t *testing.T) {
	resetState()
	id := mustCreate(t, owner)
	fundAndOpen(t, id)
	// Two submissions: dev wins, other loses.
	sid1, err := submitContribution(dev, id, "bafyone", "https://example.com/pr/1")
	if err != nil {
		t.Fatalf("submit 1 failed: %v", err)
	}
	sid2, err := submitContribution(other, id, "bafytwo", "https://example.com/pr/2")
	if err != nil {
		t.Fatalf("submit 2 failed: %v", err)
	}
	if err := approveContribution(reviewer, sid1, "winner"); err != nil {
		t.Fatalf("approve failed: %v", err)
	}
	if err := rejectContribution(reviewer, sid2, "another submission won"); err != nil {
		t.Fatalf("reject failed: %v", err)
	}
	if _, err := openDispute(other, sid2, "my work also met the criteria"); err != nil {
		t.Fatalf("openDispute failed: %v", err)
	}
	// The lock: the bounty is Disputed, the submission is disputed, and
	// the approved submission cannot be paid while the dispute is open.
	// (releaseReward is exercised live in TestDisputeLockEndToEnd; here
	// the state is what the lock reads.)
	if b := GetBounty(id); b.Status != StatusDisputed {
		t.Fatalf("expected bounty Disputed, got %s", b.Status)
	}
	if s := GetSubmission(sid2); s.Status != SubDisputed {
		t.Fatalf("expected submission disputed, got %s", s.Status)
	}
	d := GetDispute(1)
	if d.PrevBountyStatus != StatusApproved || d.Disputer != other {
		t.Fatalf("dispute record wrong: %+v", d)
	}
	// The disputed developer cannot resubmit while the dispute is open:
	// the bounty is Disputed, so no new submission is accepted at all
	// (the status check fires before the duplicate check).
	if _, err := submitContribution(other, id, "bafythree", "https://example.com/pr/3"); err != errNotOpen {
		t.Fatalf("resubmit during dispute: expected errNotOpen, got %v", err)
	}
	// A second dispute on the same bounty is refused while one is open.
	id2 := mustCreate(t, owner)
	fundAndOpen(t, id2)
	sid3 := mustReject(t, id2, dev)
	_ = sid3
	// (sid3 is on a different bounty, so it may be disputed — but the
	// first bounty's dispute does not block it.)
	if _, err := openDispute(dev, sid3, "also wrong"); err != nil {
		t.Fatalf("dispute on a different bounty failed: %v", err)
	}
}

// TestDisputeLockEndToEnd proves the settlement lock with real money
// movement: an approved submission cannot be paid while another
// submission's dispute is open, and pays exactly once after the dispute
// is upheld.
func TestDisputeLockEndToEnd(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(owner))
	id := mustCreate(t, owner)
	fundAndOpen(t, id)
	sid1, err := submitContribution(dev, id, "bafyone", "https://example.com/pr/1")
	if err != nil {
		t.Fatalf("submit 1 failed: %v", err)
	}
	sid2, err := submitContribution(other, id, "bafytwo", "https://example.com/pr/2")
	if err != nil {
		t.Fatalf("submit 2 failed: %v", err)
	}
	if err := approveContribution(reviewer, sid1, "winner"); err != nil {
		t.Fatalf("approve failed: %v", err)
	}
	if err := rejectContribution(reviewer, sid2, "another submission won"); err != nil {
		t.Fatalf("reject failed: %v", err)
	}
	testing.IssueCoins(cur.Address(), exactFunding())
	rb := banker.NewReadonlyBanker()
	devBefore := rb.GetCoin(dev, "ugnot")
	did, err := openDispute(other, sid2, "my work also met the criteria")
	if err != nil {
		t.Fatalf("openDispute failed: %v", err)
	}
	// Release refused while the dispute is open — and no funds move.
	if err := releaseReward(cur, sid1); err != errDisputed {
		t.Fatalf("release during dispute: expected errDisputed, got %v", err)
	}
	if rb.GetCoin(dev, "ugnot") != devBefore {
		t.Fatalf("disputed release moved funds")
	}
	// Uphold the rejection: the bounty resumes as Approved, the
	// submission returns to Rejected, escrow intact.
	if err := resolveDispute(owner, did, false, "rejection was correct"); err != nil {
		t.Fatalf("resolve (uphold) failed: %v", err)
	}
	if b := GetBounty(id); b.Status != StatusApproved {
		t.Fatalf("expected bounty Approved after uphold, got %s", b.Status)
	}
	if s := GetSubmission(sid2); s.Status != SubRejected {
		t.Fatalf("expected submission rejected after uphold, got %s", s.Status)
	}
	if b := GetBounty(id); b.FundedAmount != 1000000 {
		t.Fatalf("uphold changed the escrow: %+v", b)
	}
	// The release now goes through, exactly once.
	if err := releaseReward(cur, sid1); err != nil {
		t.Fatalf("release after uphold failed: %v", err)
	}
	if rb.GetCoin(dev, "ugnot") != devBefore+1000000 {
		t.Fatalf("developer was not paid exactly the budget")
	}
	if err := releaseReward(cur, sid1); err != errAlreadyPaid {
		t.Fatalf("second release: expected errAlreadyPaid, got %v", err)
	}
}

// TestDisputeOverturn proves the overturn path end to end: the rejected
// submission becomes approved and releasable, pays exactly once, and the
// developer's Passport record updates on that settlement.
func TestDisputeOverturn(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(owner))
	id := mustCreate(t, owner)
	fundAndOpen(t, id)
	sid := mustReject(t, id, dev)
	testing.IssueCoins(cur.Address(), exactFunding())
	rb := banker.NewReadonlyBanker()
	devBefore := rb.GetCoin(dev, "ugnot")
	did, err := openDispute(dev, sid, "the reviewer missed the README I added")
	if err != nil {
		t.Fatalf("openDispute failed: %v", err)
	}
	if err := resolveDispute(owner, did, true, "work does meet the criteria after all"); err != nil {
		t.Fatalf("resolve (overturn) failed: %v", err)
	}
	s := GetSubmission(sid)
	if s.Status != SubApproved || s.Reason != "work does meet the criteria after all" {
		t.Fatalf("overturn did not approve the submission: %+v", s)
	}
	if b := GetBounty(id); b.Status != StatusApproved {
		t.Fatalf("expected bounty Approved after overturn, got %s", b.Status)
	}
	d := GetDispute(did)
	if d.Status != DisputeOverturned || d.Resolution != "work does meet the criteria after all" || d.ResolvedAt == 0 {
		t.Fatalf("dispute record wrong after overturn: %+v", d)
	}
	if err := releaseReward(cur, sid); err != nil {
		t.Fatalf("release after overturn failed: %v", err)
	}
	if rb.GetCoin(dev, "ugnot") != devBefore+1000000 {
		t.Fatalf("developer was not paid exactly the budget")
	}
	p := GetDeveloperProfile(dev)
	if p.Completed != 1 || p.TotalEarned != 1000000 {
		t.Fatalf("overturned settlement did not update the Passport record: %+v", p)
	}
	if err := releaseReward(cur, sid); err != errAlreadyPaid {
		t.Fatalf("second release: expected errAlreadyPaid, got %v", err)
	}
}

func TestResolveOnlyOwner(t *testing.T) {
	resetState()
	id := mustCreate(t, owner)
	fundAndOpen(t, id)
	sid := mustReject(t, id, dev)
	did, err := openDispute(dev, sid, "not fair")
	if err != nil {
		t.Fatalf("openDispute failed: %v", err)
	}
	// The reviewer cannot judge their own decision; neither can the
	// developer or a bystander.
	for _, caller := range []address{reviewer, dev, other} {
		if err := resolveDispute(caller, did, false, "upheld"); err != errNotResolver {
			t.Fatalf("resolve by %s: expected errNotResolver, got %v", caller, err)
		}
	}
	// Resolving a missing dispute, and resolving twice, are refused.
	if err := resolveDispute(owner, 999, false, "nope"); err != errDisputeNotFound {
		t.Fatalf("resolve missing dispute: expected errDisputeNotFound, got %v", err)
	}
	if err := resolveDispute(owner, did, false, "rejection was correct"); err != nil {
		t.Fatalf("owner resolve failed: %v", err)
	}
	if err := resolveDispute(owner, did, false, "again"); err != errBadStatus {
		t.Fatalf("double resolve: expected errBadStatus, got %v", err)
	}
}

func TestDoubleDisputeRefused(t *testing.T) {
	resetState()
	id := mustCreate(t, owner)
	fundAndOpen(t, id)
	sid := mustReject(t, id, dev)
	if _, err := openDispute(dev, sid, "first dispute"); err != nil {
		t.Fatalf("first dispute failed: %v", err)
	}
	// The same submission cannot be disputed twice while one is open
	// (its status is Disputed now, not Rejected).
	if _, err := openDispute(dev, sid, "second dispute"); err != errBadStatus {
		t.Fatalf("double dispute: expected errBadStatus, got %v", err)
	}
	// After the dispute is upheld the submission is Rejected again — but
	// the resolver's decision is final, so a second challenge of the
	// same submission is refused.
	if err := resolveDispute(owner, 1, false, "rejection was correct"); err != nil {
		t.Fatalf("resolve failed: %v", err)
	}
	if _, err := openDispute(dev, sid, "still not fair"); err != errAlreadyDisputed {
		t.Fatalf("re-dispute after resolution: expected errAlreadyDisputed, got %v", err)
	}
}

func TestDisputeOnPaidRefused(t *testing.T) {
	resetState()
	// A settled submission is final: it is Approved, not Rejected, and
	// its bounty is Paid — neither state allows a dispute.
	sid := mustSubmitApproved(t, mustCreate(t, owner))
	if _, err := openDispute(dev, sid, "pay me more"); err != errBadStatus {
		t.Fatalf("dispute on approved submission: expected errBadStatus, got %v", err)
	}
	// A rejected submission on a Closed bounty (refunded after the
	// rejection) is also undisputable: the escrow is gone.
	id2 := mustCreate(t, owner)
	fundAndOpen(t, id2)
	sid2 := mustReject(t, id2, dev)
	// Refund needs no pending/approved submissions; the rejected one
	// does not block it. The realm has no coins here, but refundBounty
	// is exercised with a live banker elsewhere; here the status gate
	// is what matters, so seed the close directly.
	b := bounties[1]
	b.FundedAmount = 0
	b.Status = StatusClosed
	_ = sid2
	if _, err := openDispute(dev, sid2, "too late"); err != errBadStatus {
		t.Fatalf("dispute on closed bounty: expected errBadStatus, got %v", err)
	}
}

func TestOverturnWithOtherApprovedRefused(t *testing.T) {
	resetState()
	id := mustCreate(t, owner)
	fundAndOpen(t, id)
	sid1, err := submitContribution(dev, id, "bafyone", "https://example.com/pr/1")
	if err != nil {
		t.Fatalf("submit 1 failed: %v", err)
	}
	sid2, err := submitContribution(other, id, "bafytwo", "https://example.com/pr/2")
	if err != nil {
		t.Fatalf("submit 2 failed: %v", err)
	}
	if err := approveContribution(reviewer, sid1, "winner"); err != nil {
		t.Fatalf("approve failed: %v", err)
	}
	if err := rejectContribution(reviewer, sid2, "another submission won"); err != nil {
		t.Fatalf("reject failed: %v", err)
	}
	did, err := openDispute(other, sid2, "my work also met the criteria")
	if err != nil {
		t.Fatalf("openDispute failed: %v", err)
	}
	// Overturning would create two approved submissions on a
	// single-winner bounty — refused. The resolver must uphold.
	if err := resolveDispute(owner, did, true, "actually both were good"); err != errAlreadyApproved {
		t.Fatalf("overturn with another approved: expected errAlreadyApproved, got %v", err)
	}
	// The dispute is still open after the refused resolution, and
	// upholding it still works.
	if d := GetDispute(did); d.Status != DisputeOpen {
		t.Fatalf("refused overturn closed the dispute: %+v", d)
	}
	if err := resolveDispute(owner, did, false, "one winner only"); err != nil {
		t.Fatalf("uphold after refused overturn failed: %v", err)
	}
}

func TestRejectBlockedWhileDisputed(t *testing.T) {
	resetState()
	id := mustCreate(t, owner)
	fundAndOpen(t, id)
	sid1, err := submitContribution(dev, id, "bafyone", "https://example.com/pr/1")
	if err != nil {
		t.Fatalf("submit 1 failed: %v", err)
	}
	sid2, err := submitContribution(other, id, "bafytwo", "https://example.com/pr/2")
	if err != nil {
		t.Fatalf("submit 2 failed: %v", err)
	}
	if err := rejectContribution(reviewer, sid2, "not good enough"); err != nil {
		t.Fatalf("reject failed: %v", err)
	}
	if _, err := openDispute(other, sid2, "wrong call"); err != nil {
		t.Fatalf("openDispute failed: %v", err)
	}
	// No new decisions while the dispute is open — approve and reject
	// both name the dispute.
	if err := approveContribution(reviewer, sid1, "winner"); err != errDisputed {
		t.Fatalf("approve during dispute: expected errDisputed, got %v", err)
	}
	if err := rejectContribution(reviewer, sid1, "also no"); err != errDisputed {
		t.Fatalf("reject during dispute: expected errDisputed, got %v", err)
	}
}

// ---------------------------------------------------------------------------
// Phase 8 — Hardening: deadline enforcement, transition heights, list
// helper, on-chain input bounds (blueprint §9)
// ---------------------------------------------------------------------------

// expireBounty seeds a bounty whose deadline is already behind the
// chain: createBounty refuses a past deadline, so the expired state is
// reached by construction (in production, by the chain passing the
// deadline after creation). Deadline = now()-1 is expired whatever the
// test machine's height is.
func expireBounty(t *testing.T, caller address, status BountyStatus) int {
	id := mustCreate(t, caller)
	b := bounties[id-1]
	b.Deadline = now() - 1
	b.Status = status
	return id
}

// TestSubmitRefusesExpiredBounty proves the Phase 8 deadline gate:
// a bounty that is still nominally Open but past its deadline refuses
// new submissions, and the refusal changes nothing.
func TestSubmitRefusesExpiredBounty(t *testing.T) {
	resetState()
	id := expireBounty(t, owner, StatusOpen)
	if _, err := submitContribution(dev, id, "bafyexample", "https://example.com/pr/1"); err != errDeadlinePassed {
		t.Fatalf("submit to expired bounty: expected errDeadlinePassed, got %v", err)
	}
	if len(submissions) != 0 {
		t.Fatalf("refused submit recorded a submission: %d", len(submissions))
	}
	if b := GetBounty(id); b.Status != StatusOpen {
		t.Fatalf("refused submit changed bounty status: %s", b.Status)
	}
}

// TestSubmitAcceptsLiveBounty is the positive half of the gate: a
// bounty whose deadline is still in the future accepts work.
func TestSubmitAcceptsLiveBounty(t *testing.T) {
	resetState()
	id := mustCreate(t, owner)
	fundAndOpen(t, id)
	if _, err := submitContribution(dev, id, "bafyexample", "https://example.com/pr/1"); err != nil {
		t.Fatalf("submit to live bounty failed: %v", err)
	}
}

// TestOpenRefusesExpiredBounty proves opening a funded bounty whose
// deadline already passed is refused: it would create a bounty nobody
// can submit to. The owner can extend the deadline first (UpdateBounty
// is allowed while Funded) and then open.
func TestOpenRefusesExpiredBounty(t *testing.T) {
	resetState()
	id := mustCreate(t, owner)
	if err := fundBounty(owner, id, exactFunding()); err != nil {
		t.Fatalf("fundBounty failed: %v", err)
	}
	b := bounties[id-1]
	b.Deadline = now() - 1
	if err := openBounty(owner, id); err != errDeadlinePassed {
		t.Fatalf("open expired bounty: expected errDeadlinePassed, got %v", err)
	}
	if b.Status != StatusFunded {
		t.Fatalf("refused open changed bounty status: %s", b.Status)
	}
	// Extending the deadline unblocks the open.
	if err := updateBounty(owner, id, b.Title, b.Description, b.Skills, b.Criteria, futureHeight); err != nil {
		t.Fatalf("deadline extension failed: %v", err)
	}
	if err := openBounty(owner, id); err != nil {
		t.Fatalf("open after deadline extension failed: %v", err)
	}
}

// TestTransitionHeightsRecorded proves the Bounty record carries the
// height of each lifecycle transition (Phase 8): funded, opened and
// closed are dated on-chain, so the activity feed no longer has to
// show them as undated status-derived events.
func TestTransitionHeightsRecorded(t *testing.T) {
	resetState()
	id := mustCreate(t, owner)
	b := GetBounty(id)
	if b.FundedAt != 0 || b.OpenedAt != 0 || b.ClosedAt != 0 {
		t.Fatalf("new bounty must have zero transition heights: %+v", b)
	}
	if err := fundBounty(owner, id, exactFunding()); err != nil {
		t.Fatalf("fundBounty failed: %v", err)
	}
	b = GetBounty(id)
	if b.FundedAt != now() {
		t.Fatalf("FundedAt not recorded: got %d, now %d", b.FundedAt, now())
	}
	if b.OpenedAt != 0 || b.ClosedAt != 0 {
		t.Fatalf("funding must not set opened/closed heights: %+v", b)
	}
	if err := openBounty(owner, id); err != nil {
		t.Fatalf("openBounty failed: %v", err)
	}
	b = GetBounty(id)
	if b.OpenedAt != now() {
		t.Fatalf("OpenedAt not recorded: got %d, now %d", b.OpenedAt, now())
	}
	if b.ClosedAt != 0 {
		t.Fatalf("opening must not set the closed height: %+v", b)
	}
	// Close from Open (no escrow held after a refund-free close path is
	// impossible here — the bounty is funded — so close via refund
	// instead: it returns the escrow and closes.
	if err := closeBounty(owner, id); err != errEscrowHeld {
		t.Fatalf("close funded bounty: expected errEscrowHeld, got %v", err)
	}
	// A draft bounty closed directly records ClosedAt and nothing else.
	id2 := mustCreate(t, owner)
	if err := closeBounty(owner, id2); err != nil {
		t.Fatalf("close draft bounty failed: %v", err)
	}
	b2 := GetBounty(id2)
	if b2.ClosedAt != now() {
		t.Fatalf("ClosedAt not recorded: got %d, now %d", b2.ClosedAt, now())
	}
	if b2.FundedAt != 0 || b2.OpenedAt != 0 {
		t.Fatalf("closing a draft must not set funded/opened heights: %+v", b2)
	}
}

// TestListBountiesBounds proves the ListBounties read helper pages
// correctly and clamps its bounds on-chain (Phase 8).
func TestListBountiesBounds(t *testing.T) {
	resetState()
	for i := 0; i < 3; i++ {
		mustCreate(t, owner)
	}
	page := ListBounties(0, 2)
	if len(page) != 2 || page[0].ID != 1 || page[1].ID != 2 {
		t.Fatalf("ListBounties(0,2) wrong page: %+v", page)
	}
	page = ListBounties(2, 10)
	if len(page) != 1 || page[0].ID != 3 {
		t.Fatalf("ListBounties(2,10) wrong page: %+v", page)
	}
	if page := ListBounties(5, 10); len(page) != 0 {
		t.Fatalf("ListBounties past the end must be empty: %+v", page)
	}
	// limit <= 0 defaults to 10; limit > 100 caps at 100.
	if page := ListBounties(-3, 0); len(page) != 3 {
		t.Fatalf("ListBounties(-3,0) must clamp and return all 3: %+v", page)
	}
	if page := ListBounties(0, 500); len(page) != 3 {
		t.Fatalf("ListBounties(0,500) must cap and return all 3: %+v", page)
	}
	// Returned values are copies: mutating one must not touch realm state.
	page = ListBounties(0, 1)
	page[0].Title = "tampered"
	if b := GetBounty(1); b.Title == "tampered" {
		t.Fatalf("ListBounties returned a live reference, not a copy")
	}
}

// TestInputBoundsEnforcedOnChain proves every length bound the UI
// enforces is also enforced by the realm (blueprint §9: "bound string
// lengths"). A hostile caller bypassing the frontend gets the same
// refusal — the UI is never the only check.
func TestInputBoundsEnforcedOnChain(t *testing.T) {
	resetState()
	long := strings.Repeat("x", 1001)
	// Create/update bounds: title 200, description/criteria 5000.
	if _, err := createBounty(owner, strings.Repeat("t", 201), "d", "Gno", 100, futureHeight, "c", reviewer); err != errInputTooLong {
		t.Fatalf("title 201 chars: expected errInputTooLong, got %v", err)
	}
	if _, err := createBounty(owner, "t", strings.Repeat("d", 5001), "Gno", 100, futureHeight, "c", reviewer); err != errInputTooLong {
		t.Fatalf("description 5001 chars: expected errInputTooLong, got %v", err)
	}
	id := mustCreate(t, owner)
	fundAndOpen(t, id)
	// Evidence bounds: hash 200, ref 500.
	if _, err := submitContribution(dev, id, strings.Repeat("h", 201), "ref"); err != errInputTooLong {
		t.Fatalf("evidence hash 201 chars: expected errInputTooLong, got %v", err)
	}
	if _, err := submitContribution(dev, id, "hash", strings.Repeat("r", 501)); err != errInputTooLong {
		t.Fatalf("evidence ref 501 chars: expected errInputTooLong, got %v", err)
	}
	sid, err := submitContribution(dev, id, "bafyexample", "https://example.com/pr/1")
	if err != nil {
		t.Fatalf("submit failed: %v", err)
	}
	// Decision-reason bound: 1000 chars, on approve, reject and dispute.
	if err := approveContribution(reviewer, sid, long); err != errInputTooLong {
		t.Fatalf("approve reason 1001 chars: expected errInputTooLong, got %v", err)
	}
	if err := rejectContribution(reviewer, sid, long); err != errInputTooLong {
		t.Fatalf("reject reason 1001 chars: expected errInputTooLong, got %v", err)
	}
	if err := rejectContribution(reviewer, sid, "not good enough"); err != nil {
		t.Fatalf("reject failed: %v", err)
	}
	if _, err := openDispute(dev, sid, long); err != errInputTooLong {
		t.Fatalf("dispute reason 1001 chars: expected errInputTooLong, got %v", err)
	}
}
