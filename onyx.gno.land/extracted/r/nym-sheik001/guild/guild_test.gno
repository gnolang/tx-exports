package guild

import (
	"chain"
	"chain/runtime/unsafe"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

// Each test uses its own addresses so that shared package state
// (members, proposals) does not leak between tests.

func ensureMember(addr address) {
	testing.SetOriginCaller(addr)
	if !isMember(addr) {
		Join()
	}
}

func expectPanic(t *testing.T, name string, fn func()) {
	t.Helper()
	defer func() {
		if recover() == nil {
			t.Fatalf("%s: expected panic, got none", name)
		}
	}()
	fn()
}

func TestNonMemberCannotPropose(t *testing.T) {
	outsider := address("g1outsider_propose_000000000000000000")
	testing.SetOriginCaller(outsider)
	expectPanic(t, "non-member propose", func() {
		Propose("x", "y", address("g1payee_a0000000000000000000000000000"), 10)
	})
}

func TestNonMemberCannotVote(t *testing.T) {
	member := address("g1member_vote_00000000000000000000000")
	outsider := address("g1outsider_vote_0000000000000000000000")

	ensureMember(member)
	id := Propose("x", "y", address("g1payee_b0000000000000000000000000000"), 10)

	testing.SetOriginCaller(outsider)
	expectPanic(t, "non-member vote", func() {
		Vote(id, true)
	})
}

func TestDoubleVoteRejected(t *testing.T) {
	member := address("g1member_double_0000000000000000000000")

	ensureMember(member)
	id := Propose("x", "y", address("g1payee_c0000000000000000000000000000"), 10)
	Vote(id, true)

	expectPanic(t, "double vote", func() {
		Vote(id, false)
	})
}

func TestVoteAfterDeadlineRejected(t *testing.T) {
	member := address("g1member_late_000000000000000000000000")

	ensureMember(member)
	id := Propose("x", "y", address("g1payee_d0000000000000000000000000000"), 10)

	testing.SkipHeights(votingPeriodBlocks + 1)
	expectPanic(t, "late vote", func() {
		Vote(id, true)
	})
}

func TestExecuteWithoutQuorumFails(cur realm, t *testing.T) {
	member := address("g1member_quorum_00000000000000000000000")

	ensureMember(member)
	id := Propose("x", "y", address("g1payee_e0000000000000000000000000000"), 10)
	Vote(id, true) // one vote, quorum is 2

	testing.SkipHeights(votingPeriodBlocks + 1)
	// Execute crosses into the realm, so a plain recover() cannot catch its
	// panic; use the abort assertion instead.
	uassert.AbortsWithMessage(t, cur, "quorum not reached", func() {
		Execute(cross(cur), id)
	})
}

func TestExecuteTiedFails(cur realm, t *testing.T) {
	a := address("g1member_tie_a_000000000000000000000000")
	b := address("g1member_tie_b_000000000000000000000000")

	ensureMember(a)
	ensureMember(b)

	testing.SetOriginCaller(a)
	id := Propose("x", "y", address("g1payee_f0000000000000000000000000000"), 10)
	Vote(id, true)

	testing.SetOriginCaller(b)
	Vote(id, false)

	testing.SkipHeights(votingPeriodBlocks + 1)
	uassert.AbortsWithMessage(t, cur, "proposal did not pass", func() {
		Execute(cross(cur), id)
	})
}

// Happy path: needs funds in the realm treasury. The treasury is funded here
// with testing.IssueCoins to the realm address. The address must be captured
// BEFORE any testing.SetOriginCaller call: SetOriginCaller switches the
// current realm to the caller's user realm, so resolving it afterwards
// would fund the member instead of the treasury.
func TestPassingProposalExecutesOnce(cur realm, t *testing.T) {
	realmAddr := unsafe.CurrentRealm().Address()
	a := address("g1member_pass_a_000000000000000000000000")
	b := address("g1member_pass_b_000000000000000000000000")
	payee := address("g1payee_pass_0000000000000000000000000000")

	ensureMember(a)
	ensureMember(b)

	testing.SetOriginCaller(a)
	id := Propose("pay", "test payout", payee, 10)
	Vote(id, true)

	testing.SetOriginCaller(b)
	Vote(id, true)

	testing.IssueCoins(realmAddr, chain.Coins{chain.Coin{Denom: "ugnot", Amount: 100}})

	testing.SkipHeights(votingPeriodBlocks + 1)
	Execute(cross(cur), id)

	uassert.AbortsWithMessage(t, cur, "already executed", func() {
		Execute(cross(cur), id)
	})
}
