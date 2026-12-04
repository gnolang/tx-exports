package guild4

import (
	"chain"
	"chain/runtime/unsafe"
	"testing"

	avl "gno.land/p/nt/avl/v0"
	"gno.land/p/nt/uassert/v0"
)

// Every test starts from empty state. Founders are the first members who
// joined directly; later members are admitted by vouch.
var founders []address

func resetState() {
	members = avl.Tree{}
	memberCount = 0
	foundingDone = false
	applicants = avl.Tree{}
	vouchKeys = avl.Tree{}
	proposals = avl.Tree{}
	votes = avl.Tree{}
	bounties = avl.Tree{}
	nextID = 0
	nextBountyID = 0
	founders = nil
}

// ensureMember admits addr: directly during founding, otherwise by Apply and
// vouches from the first two founders.
func ensureMember(cur realm, addr address) {
	if activeMember(addr) {
		return
	}
	if !foundingDone {
		testing.SetRealm(testing.NewUserRealm(addr))
		Join(cross(cur))
		founders = append(founders, addr)
		return
	}
	testing.SetRealm(testing.NewUserRealm(addr))
	Apply(cross(cur))
	testing.SetRealm(testing.NewUserRealm(founders[0]))
	Vouch(cross(cur), addr)
	testing.SetRealm(testing.NewUserRealm(founders[1]))
	Vouch(cross(cur), addr)
}

// ---------- proposals and voting ----------

func TestNonMemberCannotPropose(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(address("g1outsider_propose_000000000000000000")))
	uassert.AbortsWithMessage(t, cur, "caller is not a guild member", func() {
		Propose(cross(cur), KindSignal, "x", "y", "", 0)
	})
}

func TestNonMemberCannotVote(cur realm, t *testing.T) {
	resetState()
	member := address("g1member_vote_00000000000000000000000")
	ensureMember(cur, member)
	testing.SetRealm(testing.NewUserRealm(member))
	id := Propose(cross(cur), KindSignal, "x", "y", "", 0)
	testing.SetRealm(testing.NewUserRealm(address("g1outsider_vote_0000000000000000000000")))
	uassert.AbortsWithMessage(t, cur, "caller is not a guild member", func() {
		Vote(cross(cur), id, true)
	})
}

func TestDoubleVoteRejected(cur realm, t *testing.T) {
	resetState()
	member := address("g1member_double_0000000000000000000000")
	ensureMember(cur, member)
	testing.SetRealm(testing.NewUserRealm(member))
	id := Propose(cross(cur), KindSignal, "x", "y", "", 0)
	Vote(cross(cur), id, true)
	uassert.AbortsWithMessage(t, cur, "already voted", func() {
		Vote(cross(cur), id, false)
	})
}

func TestVoteAfterDeadlineRejected(cur realm, t *testing.T) {
	resetState()
	member := address("g1member_late_000000000000000000000000")
	ensureMember(cur, member)
	testing.SetRealm(testing.NewUserRealm(member))
	id := Propose(cross(cur), KindSignal, "x", "y", "", 0)
	testing.SkipHeights(votingPeriodBlocks + 1)
	uassert.AbortsWithMessage(t, cur, "voting period has ended", func() {
		Vote(cross(cur), id, true)
	})
}

func TestExecuteWithoutQuorumFails(cur realm, t *testing.T) {
	resetState()
	a := address("g1member_quorum_a_00000000000000000000")
	b := address("g1member_quorum_b_00000000000000000000")
	ensureMember(cur, a)
	ensureMember(cur, b)
	testing.SetRealm(testing.NewUserRealm(a))
	id := Propose(cross(cur), KindSignal, "x", "y", "", 0)
	Vote(cross(cur), id, true)
	testing.SkipHeights(votingPeriodBlocks + 1)
	uassert.AbortsWithMessage(t, cur, "quorum not reached", func() {
		Execute(cross(cur), id)
	})
}

func TestExecuteTiedFails(cur realm, t *testing.T) {
	resetState()
	a := address("g1member_tie_a_000000000000000000000000")
	b := address("g1member_tie_b_000000000000000000000000")
	ensureMember(cur, a)
	ensureMember(cur, b)
	testing.SetRealm(testing.NewUserRealm(a))
	id := Propose(cross(cur), KindSignal, "x", "y", "", 0)
	Vote(cross(cur), id, true)
	testing.SetRealm(testing.NewUserRealm(b))
	Vote(cross(cur), id, false)
	testing.SkipHeights(votingPeriodBlocks + 1)
	uassert.AbortsWithMessage(t, cur, "proposal did not pass", func() {
		Execute(cross(cur), id)
	})
}

func TestSignalProposalExecutesWithoutFunds(cur realm, t *testing.T) {
	resetState()
	a := address("g1member_signal_a_00000000000000000000000")
	b := address("g1member_signal_b_00000000000000000000000")
	ensureMember(cur, a)
	ensureMember(cur, b)
	testing.SetRealm(testing.NewUserRealm(a))
	id := Propose(cross(cur), KindSignal, "Adopt weekly sync", "", "", 0)
	Vote(cross(cur), id, true)
	testing.SetRealm(testing.NewUserRealm(b))
	Vote(cross(cur), id, true)
	testing.SkipHeights(votingPeriodBlocks + 1)
	Execute(cross(cur), id)
	uassert.AbortsWithMessage(t, cur, "already executed", func() {
		Execute(cross(cur), id)
	})
}

// ---------- Governance Library integration (guild4-specific) ----------
//
// These tests verify that guild4 genuinely consumes the deployed Governance
// Library and that the library's semantics match guild3's established
// behavior. They do not test the library itself (that is covered by the
// library's own 16 tests); they test that guild4's delegation produces the
// same results guild3 produced locally.

// TestLibraryQuorumMatchesGuild3 verifies that quorumNeeded() — which now
// delegates to governance.QuorumNeeded — returns the same values guild3's
// local formula returned: max(2, ceil(memberCount*40/100)).
func TestLibraryQuorumMatchesGuild3(cur realm, t *testing.T) {
	resetState()
	// 0 members: minimum applies.
	if q := quorumNeeded(); q != 2 {
		t.Fatalf("quorum with 0 members: got %d, want 2", q)
	}
	// 1 member: ceil(40%) = 1, floor at 2.
	a := address("g1member_q1_000000000000000000000000000")
	ensureMember(cur, a)
	if q := quorumNeeded(); q != 2 {
		t.Fatalf("quorum with 1 member: got %d, want 2", q)
	}
	// 2 members: ceil(80%) = 1, floor at 2.
	b := address("g1member_q2_000000000000000000000000000")
	ensureMember(cur, b)
	if q := quorumNeeded(); q != 2 {
		t.Fatalf("quorum with 2 members: got %d, want 2", q)
	}
	// 3 members: ceil(120%) = 2.
	c := address("g1member_q3_000000000000000000000000000")
	ensureMember(cur, c)
	if q := quorumNeeded(); q != 2 {
		t.Fatalf("quorum with 3 members: got %d, want 2", q)
	}
	// 5 members: ceil(200%) = 2.
	d := address("g1member_q4_000000000000000000000000000")
	e := address("g1member_q5_000000000000000000000000000")
	ensureMember(cur, d)
	ensureMember(cur, e)
	if q := quorumNeeded(); q != 2 {
		t.Fatalf("quorum with 5 members: got %d, want 2", q)
	}
	// 10 members: ceil(400%) = 4. The vouch limit (5 per member) makes it
	// impractical to admit 5 more members through the normal flow here, so
	// set the count directly. quorumNeeded() only reads memberCount, and the
	// formula is what this test pins.
	memberCount = 10
	if q := quorumNeeded(); q != 4 {
		t.Fatalf("quorum with 10 members: got %d, want 4", q)
	}
	// 25 members: ceil(1000%) = 10.
	memberCount = 25
	if q := quorumNeeded(); q != 10 {
		t.Fatalf("quorum with 25 members: got %d, want 10", q)
	}
}

// TestLibraryStatusStrings verifies that statusOf() — which now delegates to
// governance.Status — returns all six status strings with the same check
// order as guild3: cancelled, executed, open, failed (quorum not reached),
// failed (rejected), passed (ready to execute).
func TestLibraryStatusStrings(cur realm, t *testing.T) {
	resetState()
	a := address("g1member_st_a_00000000000000000000000")
	b := address("g1member_st_b_00000000000000000000000")
	ensureMember(cur, a)
	ensureMember(cur, b)
	testing.SetRealm(testing.NewUserRealm(a))
	id := Propose(cross(cur), KindSignal, "status test", "desc", "", 0)

	// Open: height is at or before the deadline.
	p := getProposal(id)
	if s := statusOf(p); s != "open" {
		t.Fatalf("status before deadline: got %q, want %q", s, "open")
	}

	// Cancelled: proposer cancels before any vote.
	Cancel(cross(cur), id)
	if s := statusOf(p); s != "cancelled" {
		t.Fatalf("status after cancel: got %q, want %q", s, "cancelled")
	}

	// Failed (quorum not reached): a second proposal, one yes vote, then
	// the deadline passes with only 1 of 2 quorum votes.
	testing.SetRealm(testing.NewUserRealm(a))
	id2 := Propose(cross(cur), KindSignal, "quorum test", "desc", "", 0)
	Vote(cross(cur), id2, true)
	testing.SkipHeights(votingPeriodBlocks + 1)
	p2 := getProposal(id2)
	if s := statusOf(p2); s != "failed (quorum not reached)" {
		t.Fatalf("status with 1/2 votes: got %q, want %q", s, "failed (quorum not reached)")
	}

	// Failed (rejected): a third proposal, one yes and one no (quorum met,
	// tied), then the deadline passes.
	testing.SetRealm(testing.NewUserRealm(a))
	id3 := Propose(cross(cur), KindSignal, "tie test", "desc", "", 0)
	Vote(cross(cur), id3, true)
	testing.SetRealm(testing.NewUserRealm(b))
	Vote(cross(cur), id3, false)
	testing.SkipHeights(votingPeriodBlocks + 1)
	p3 := getProposal(id3)
	if s := statusOf(p3); s != "failed (rejected)" {
		t.Fatalf("status tied: got %q, want %q", s, "failed (rejected)")
	}

	// Passed (ready to execute): a fourth proposal, two yes votes, then
	// the deadline passes.
	testing.SetRealm(testing.NewUserRealm(a))
	id4 := Propose(cross(cur), KindSignal, "pass test", "desc", "", 0)
	Vote(cross(cur), id4, true)
	testing.SetRealm(testing.NewUserRealm(b))
	Vote(cross(cur), id4, true)
	testing.SkipHeights(votingPeriodBlocks + 1)
	p4 := getProposal(id4)
	if s := statusOf(p4); s != "passed (ready to execute)" {
		t.Fatalf("status passed: got %q, want %q", s, "passed (ready to execute)")
	}

	// Executed: execute the passed proposal, then the status is executed.
	Execute(cross(cur), id4)
	if s := statusOf(p4); s != "executed" {
		t.Fatalf("status after execute: got %q, want %q", s, "executed")
	}
}

// TestExecutePreservesGuild3Messages verifies that Execute still panics with
// guild3's exact messages even though the outcome is now evaluated by
// governance.Outcome. The library returns "rejected" where guild3 said
// "proposal did not pass"; guild4 translates it so the on-chain error is
// unchanged. (The quorum case is covered by TestExecuteWithoutQuorumFails and
// the tie case by TestExecuteTiedFails; this test pins the mapping explicitly
// for the library integration.)
func TestExecutePreservesGuild3Messages(cur realm, t *testing.T) {
	resetState()
	a := address("g1member_msg_a_0000000000000000000000")
	b := address("g1member_msg_b_0000000000000000000000")
	ensureMember(cur, a)
	ensureMember(cur, b)
	// Quorum not reached: 1 yes vote of 2 required.
	testing.SetRealm(testing.NewUserRealm(a))
	id := Propose(cross(cur), KindSignal, "msg test", "desc", "", 0)
	Vote(cross(cur), id, true)
	testing.SkipHeights(votingPeriodBlocks + 1)
	uassert.AbortsWithMessage(t, cur, "quorum not reached", func() {
		Execute(cross(cur), id)
	})
	// Rejected (tied): quorum met, yes does not exceed no. The library's
	// "rejected" must surface as guild3's "proposal did not pass".
	testing.SetRealm(testing.NewUserRealm(a))
	id2 := Propose(cross(cur), KindSignal, "msg test 2", "desc", "", 0)
	Vote(cross(cur), id2, true)
	testing.SetRealm(testing.NewUserRealm(b))
	Vote(cross(cur), id2, false)
	testing.SkipHeights(votingPeriodBlocks + 1)
	uassert.AbortsWithMessage(t, cur, "proposal did not pass", func() {
		Execute(cross(cur), id2)
	})
}

func TestRemoveMemberProposal(cur realm, t *testing.T) {
	resetState()
	a := address("g1member_remove_a_0000000000000000000000")
	b := address("g1member_remove_b_0000000000000000000000")
	c := address("g1member_remove_c_0000000000000000000000")
	ensureMember(cur, a)
	ensureMember(cur, b)
	ensureMember(cur, c)
	testing.SetRealm(testing.NewUserRealm(a))
	id := Propose(cross(cur), KindRemoveMember, "Remove inactive member", "", c, 0)
	Vote(cross(cur), id, true)
	testing.SetRealm(testing.NewUserRealm(b))
	Vote(cross(cur), id, true)
	testing.SkipHeights(votingPeriodBlocks + 1)
	Execute(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(c))
	uassert.AbortsWithMessage(t, cur, "caller is not a guild member", func() {
		Vote(cross(cur), id, true)
	})
}

func TestRejectsMarkupInTitle(cur realm, t *testing.T) {
	resetState()
	member := address("g1member_markup_0000000000000000000000")
	ensureMember(cur, member)
	testing.SetRealm(testing.NewUserRealm(member))
	uassert.AbortsWithMessage(t, cur, "title contains disallowed characters", func() {
		Propose(cross(cur), KindSignal, "<img src=x onerror=alert(1)>", "", "", 0)
	})
}

func TestRejectsBidiControlInDescription(cur realm, t *testing.T) {
	resetState()
	member := address("g1member_bidi_00000000000000000000000")
	ensureMember(cur, member)
	testing.SetRealm(testing.NewUserRealm(member))
	uassert.AbortsWithMessage(t, cur, "description contains disallowed characters", func() {
		Propose(cross(cur), KindSignal, "ok", "evil\u202Etext", "", 0)
	})
}

func TestTitleLengthLimit(cur realm, t *testing.T) {
	resetState()
	member := address("g1member_length_0000000000000000000000")
	ensureMember(cur, member)
	testing.SetRealm(testing.NewUserRealm(member))
	long := ""
	for i := 0; i < maxTitleLen+1; i++ {
		long += "a"
	}
	uassert.AbortsWithMessage(t, cur, "title is too long", func() {
		Propose(cross(cur), KindSignal, long, "", "", 0)
	})
}

func TestOpenProposalLimit(cur realm, t *testing.T) {
	resetState()
	member := address("g1member_limit_0000000000000000000000")
	ensureMember(cur, member)
	testing.SetRealm(testing.NewUserRealm(member))
	for i := 0; i < maxOpenPerMember; i++ {
		Propose(cross(cur), KindSignal, "x", "", "", 0)
	}
	uassert.AbortsWithMessage(t, cur, "too many open proposals for this member", func() {
		Propose(cross(cur), KindSignal, "x", "", "", 0)
	})
}

func TestPayoutRecipientValidated(cur realm, t *testing.T) {
	resetState()
	member := address("g1member_recip_0000000000000000000000")
	ensureMember(cur, member)
	testing.SetRealm(testing.NewUserRealm(member))
	uassert.AbortsWithMessage(t, cur, "invalid recipient address", func() {
		Propose(cross(cur), KindPayout, "pay", "", address("bob"), 10)
	})
}

func TestPayoutRejectedWhenTreasuryEmpty(cur realm, t *testing.T) {
	resetState()
	member := address("g1member_empty_00000000000000000000000")
	ensureMember(cur, member)
	testing.SetRealm(testing.NewUserRealm(member))
	uassert.AbortsWithMessage(t, cur, "amount exceeds treasury balance", func() {
		Propose(cross(cur), KindPayout, "pay", "", address("g1payee_empty_00000000000000000000000000"), 10)
	})
}

func TestCancelBeforeVotes(cur realm, t *testing.T) {
	resetState()
	member := address("g1member_cancel_00000000000000000000000")
	ensureMember(cur, member)
	testing.SetRealm(testing.NewUserRealm(member))
	id := Propose(cross(cur), KindSignal, "x", "y", "", 0)
	Cancel(cross(cur), id)
	uassert.AbortsWithMessage(t, cur, "proposal was cancelled", func() {
		Vote(cross(cur), id, true)
	})
}

func TestCannotCancelAfterVote(cur realm, t *testing.T) {
	resetState()
	a := address("g1member_cancel2_a_0000000000000000000000")
	b := address("g1member_cancel2_b_0000000000000000000000")
	ensureMember(cur, a)
	ensureMember(cur, b)
	testing.SetRealm(testing.NewUserRealm(a))
	id := Propose(cross(cur), KindSignal, "x", "y", "", 0)
	testing.SetRealm(testing.NewUserRealm(b))
	Vote(cross(cur), id, true)
	testing.SetRealm(testing.NewUserRealm(a))
	uassert.AbortsWithMessage(t, cur, "cannot cancel after votes are cast", func() {
		Cancel(cross(cur), id)
	})
}

func TestOnlyProposerCanCancel(cur realm, t *testing.T) {
	resetState()
	a := address("g1member_cancel3_a_0000000000000000000000")
	b := address("g1member_cancel3_b_0000000000000000000000")
	ensureMember(cur, a)
	ensureMember(cur, b)
	testing.SetRealm(testing.NewUserRealm(a))
	id := Propose(cross(cur), KindSignal, "x", "y", "", 0)
	testing.SetRealm(testing.NewUserRealm(b))
	uassert.AbortsWithMessage(t, cur, "only the proposer can cancel", func() {
		Cancel(cross(cur), id)
	})
}

// ---------- membership ----------

func TestLeaveRemovesVotingRight(cur realm, t *testing.T) {
	resetState()
	a := address("g1member_leave_a_000000000000000000000000")
	b := address("g1member_leave_b_000000000000000000000000")
	ensureMember(cur, a)
	ensureMember(cur, b)
	testing.SetRealm(testing.NewUserRealm(a))
	id := Propose(cross(cur), KindSignal, "x", "y", "", 0)
	testing.SetRealm(testing.NewUserRealm(b))
	Leave(cross(cur))
	uassert.AbortsWithMessage(t, cur, "caller is not a guild member", func() {
		Vote(cross(cur), id, true)
	})
	if memberCount != 1 {
		t.Fatalf("expected 1 active member after leave, got %d", memberCount)
	}
}

func TestJoinClosesAfterFounding(cur realm, t *testing.T) {
	resetState()
	a := address("g1founder_a_00000000000000000000000000")
	b := address("g1founder_b_00000000000000000000000000")
	c := address("g1founder_c_00000000000000000000000000")
	d := address("g1outsider_join_0000000000000000000000")
	ensureMember(cur, a)
	ensureMember(cur, b)
	ensureMember(cur, c)
	testing.SetRealm(testing.NewUserRealm(d))
	uassert.AbortsWithMessage(t, cur, vouchMsg, func() {
		Join(cross(cur))
	})
}

func TestApplyNeedsTwoVouches(cur realm, t *testing.T) {
	resetState()
	a := address("g1founder_v_a_0000000000000000000000000")
	b := address("g1founder_v_b_0000000000000000000000000")
	c := address("g1founder_v_c_0000000000000000000000000")
	d := address("g1applicant_d_0000000000000000000000000")
	ensureMember(cur, a)
	ensureMember(cur, b)
	ensureMember(cur, c)

	testing.SetRealm(testing.NewUserRealm(d))
	Apply(cross(cur))
	testing.SetRealm(testing.NewUserRealm(a))
	Vouch(cross(cur), d)
	if activeMember(d) {
		t.Fatal("applicant admitted after one vouch")
	}
	testing.SetRealm(testing.NewUserRealm(b))
	Vouch(cross(cur), d)
	if !activeMember(d) {
		t.Fatal("applicant not admitted after two vouches")
	}
	if memberCount != 4 {
		t.Fatalf("expected 4 active members, got %d", memberCount)
	}
}

func TestCannotVouchForSelf(cur realm, t *testing.T) {
	resetState()
	a := address("g1founder_self_a_0000000000000000000000000")
	b := address("g1founder_self_b_0000000000000000000000000")
	c := address("g1founder_self_c_0000000000000000000000000")
	ensureMember(cur, a)
	ensureMember(cur, b)
	ensureMember(cur, c)
	testing.SetRealm(testing.NewUserRealm(a))
	uassert.AbortsWithMessage(t, cur, "cannot vouch for yourself", func() {
		Vouch(cross(cur), a)
	})
}

func TestDuplicateVouchRejected(cur realm, t *testing.T) {
	resetState()
	a := address("g1founder_dup_a_00000000000000000000000000")
	b := address("g1founder_dup_b_00000000000000000000000000")
	c := address("g1founder_dup_c_00000000000000000000000000")
	d := address("g1applicant_dup_d_000000000000000000000000")
	ensureMember(cur, a)
	ensureMember(cur, b)
	ensureMember(cur, c)
	testing.SetRealm(testing.NewUserRealm(d))
	Apply(cross(cur))
	testing.SetRealm(testing.NewUserRealm(a))
	Vouch(cross(cur), d)
	uassert.AbortsWithMessage(t, cur, "already vouched", func() {
		Vouch(cross(cur), d)
	})
}

func TestVouchLimitPerMember(cur realm, t *testing.T) {
	resetState()
	a := address("g1founder_lim_a_00000000000000000000000000")
	b := address("g1founder_lim_b_00000000000000000000000000")
	c := address("g1founder_lim_c_00000000000000000000000000")
	ensureMember(cur, a)
	ensureMember(cur, b)
	ensureMember(cur, c)
	for i := int64(0); i < maxVouchesGiven; i++ {
		applicant := address("g1applicant_lim_" + string(rune('a'+i)) + "_0000000000000000000000")
		testing.SetRealm(testing.NewUserRealm(applicant))
		Apply(cross(cur))
		testing.SetRealm(testing.NewUserRealm(a))
		Vouch(cross(cur), applicant)
	}
	extra := address("g1applicant_lim_extra_00000000000000000000")
	testing.SetRealm(testing.NewUserRealm(extra))
	Apply(cross(cur))
	testing.SetRealm(testing.NewUserRealm(a))
	uassert.AbortsWithMessage(t, cur, "voucher has reached the vouch limit", func() {
		Vouch(cross(cur), extra)
	})
}

// ---------- tavern bounties ----------

func TestBountyClaimSubmitThenPayoutNeedsTreasury(cur realm, t *testing.T) {
	resetState()
	a := address("g1member_bounty_a_000000000000000000000000")
	b := address("g1member_bounty_b_000000000000000000000000")
	ensureMember(cur, a)
	ensureMember(cur, b)

	testing.SetRealm(testing.NewUserRealm(a))
	id := PostBounty(cross(cur), "Write docs", "", 10)
	testing.SetRealm(testing.NewUserRealm(b))
	ClaimBounty(cross(cur), id)
	SubmitWork(cross(cur), id, "https://example.com/work")
	if getBounty(id).State != BountySubmitted {
		t.Fatal("bounty should be submitted")
	}
	testing.SetRealm(testing.NewUserRealm(a))
	uassert.AbortsWithMessage(t, cur, "reward exceeds treasury balance", func() {
		RequestBountyPayout(cross(cur), id)
	})
}

func TestPosterCannotClaimOwnBounty(cur realm, t *testing.T) {
	resetState()
	a := address("g1member_own_a_000000000000000000000000000")
	ensureMember(cur, a)
	testing.SetRealm(testing.NewUserRealm(a))
	id := PostBounty(cross(cur), "Design logo", "", 5)
	uassert.AbortsWithMessage(t, cur, "poster cannot claim their own bounty", func() {
		ClaimBounty(cross(cur), id)
	})
}

func TestOnlyClaimerSubmits(cur realm, t *testing.T) {
	resetState()
	a := address("g1member_sub_a_000000000000000000000000000")
	b := address("g1member_sub_b_000000000000000000000000000")
	c := address("g1member_sub_c_000000000000000000000000000")
	ensureMember(cur, a)
	ensureMember(cur, b)
	ensureMember(cur, c)
	testing.SetRealm(testing.NewUserRealm(a))
	id := PostBounty(cross(cur), "Translate page", "", 5)
	testing.SetRealm(testing.NewUserRealm(b))
	ClaimBounty(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(c))
	uassert.AbortsWithMessage(t, cur, "only the claimer can submit", func() {
		SubmitWork(cross(cur), id, "https://example.com/t")
	})
}

func TestSubmissionMarkupRejected(cur realm, t *testing.T) {
	resetState()
	a := address("g1member_smark_a_0000000000000000000000000")
	b := address("g1member_smark_b_0000000000000000000000000")
	ensureMember(cur, a)
	ensureMember(cur, b)
	testing.SetRealm(testing.NewUserRealm(a))
	id := PostBounty(cross(cur), "Fix bug", "", 5)
	testing.SetRealm(testing.NewUserRealm(b))
	ClaimBounty(cross(cur), id)
	uassert.AbortsWithMessage(t, cur, "submission contains disallowed characters", func() {
		SubmitWork(cross(cur), id, "<a href=x>link</a>")
	})
}

func TestReopenAbandonedBounty(cur realm, t *testing.T) {
	resetState()
	a := address("g1member_reopen_a_000000000000000000000000")
	b := address("g1member_reopen_b_000000000000000000000000")
	ensureMember(cur, a)
	ensureMember(cur, b)
	testing.SetRealm(testing.NewUserRealm(a))
	id := PostBounty(cross(cur), "Record demo", "", 5)
	testing.SetRealm(testing.NewUserRealm(b))
	ClaimBounty(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(a))
	ReopenBounty(cross(cur), id)
	if getBounty(id).State != BountyOpen || getBounty(id).Claimer != "" {
		t.Fatal("bounty should be open with no claimer after reopen")
	}
}

func TestCancelOpenBounty(cur realm, t *testing.T) {
	resetState()
	a := address("g1member_bcancel_a_00000000000000000000000")
	b := address("g1member_bcancel_b_00000000000000000000000")
	ensureMember(cur, a)
	ensureMember(cur, b)
	testing.SetRealm(testing.NewUserRealm(a))
	id := PostBounty(cross(cur), "Old idea", "", 5)
	CancelBounty(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(b))
	uassert.AbortsWithMessage(t, cur, "bounty is not open", func() {
		ClaimBounty(cross(cur), id)
	})
}

func TestBountyRewardMustBePositive(cur realm, t *testing.T) {
	resetState()
	a := address("g1member_rew_a_0000000000000000000000000000")
	ensureMember(cur, a)
	testing.SetRealm(testing.NewUserRealm(a))
	uassert.AbortsWithMessage(t, cur, "reward must be positive", func() {
		PostBounty(cross(cur), "Free work", "", 0)
	})
}

// Kept last: funding here must not affect earlier tests. Captures the realm
// address before any SetRealm call.
func TestPayoutExecutesOnce(cur realm, t *testing.T) {
	resetState()
	realmAddr := unsafe.CurrentRealm().Address()
	a := address("g1member_payout_a_0000000000000000000000")
	b := address("g1member_payout_b_0000000000000000000000")
	payee := address("g1payee_payout_0000000000000000000000000")
	ensureMember(cur, a)
	ensureMember(cur, b)

	testing.IssueCoins(realmAddr, chain.Coins{chain.Coin{Denom: "ugnot", Amount: 100}})

	testing.SetRealm(testing.NewUserRealm(a))
	id := Propose(cross(cur), KindPayout, "pay", "test payout", payee, 10)
	Vote(cross(cur), id, true)
	testing.SetRealm(testing.NewUserRealm(b))
	Vote(cross(cur), id, true)
	testing.SkipHeights(votingPeriodBlocks + 1)
	Execute(cross(cur), id)
	uassert.AbortsWithMessage(t, cur, "already executed", func() {
		Execute(cross(cur), id)
	})
}
