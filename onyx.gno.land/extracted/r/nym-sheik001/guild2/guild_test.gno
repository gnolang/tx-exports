package guild2

import (
	"chain"
	"chain/runtime/unsafe"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

// Each test uses its own addresses so that shared package state
// (members, proposals) does not leak between tests.
//
// All user-facing functions are crossing, so tests call them via cross(cur)
// after setting the caller realm with testing.SetRealm. A panic from a
// crossing call cannot be caught with recover(), so expected failures use
// uassert.AbortsWithMessage with the exact panic string.

func ensureMember(cur realm, addr address) {
	testing.SetRealm(testing.NewUserRealm(addr))
	if !isMember(addr) {
		Join(cross(cur))
	}
}

func TestNonMemberCannotPropose(cur realm, t *testing.T) {
	outsider := address("g1outsider_propose_000000000000000000")
	testing.SetRealm(testing.NewUserRealm(outsider))
	uassert.AbortsWithMessage(t, cur, "caller is not a guild member", func() {
		Propose(cross(cur), "x", "y", address("g1payee_a0000000000000000000000000000"), 10)
	})
}

func TestNonMemberCannotVote(cur realm, t *testing.T) {
	member := address("g1member_vote_00000000000000000000000")
	outsider := address("g1outsider_vote_0000000000000000000000")

	ensureMember(cur, member)
	testing.SetRealm(testing.NewUserRealm(member))
	id := Propose(cross(cur), "x", "y", address("g1payee_b0000000000000000000000000000"), 10)

	testing.SetRealm(testing.NewUserRealm(outsider))
	uassert.AbortsWithMessage(t, cur, "caller is not a guild member", func() {
		Vote(cross(cur), id, true)
	})
}

func TestDoubleVoteRejected(cur realm, t *testing.T) {
	member := address("g1member_double_0000000000000000000000")

	ensureMember(cur, member)
	testing.SetRealm(testing.NewUserRealm(member))
	id := Propose(cross(cur), "x", "y", address("g1payee_c0000000000000000000000000000"), 10)
	Vote(cross(cur), id, true)

	uassert.AbortsWithMessage(t, cur, "already voted", func() {
		Vote(cross(cur), id, false)
	})
}

func TestVoteAfterDeadlineRejected(cur realm, t *testing.T) {
	member := address("g1member_late_000000000000000000000000")

	ensureMember(cur, member)
	testing.SetRealm(testing.NewUserRealm(member))
	id := Propose(cross(cur), "x", "y", address("g1payee_d0000000000000000000000000000"), 10)

	testing.SkipHeights(votingPeriodBlocks + 1)
	uassert.AbortsWithMessage(t, cur, "voting period has ended", func() {
		Vote(cross(cur), id, true)
	})
}

func TestExecuteWithoutQuorumFails(cur realm, t *testing.T) {
	member := address("g1member_quorum_00000000000000000000000")

	ensureMember(cur, member)
	testing.SetRealm(testing.NewUserRealm(member))
	id := Propose(cross(cur), "x", "y", address("g1payee_e0000000000000000000000000000"), 10)
	Vote(cross(cur), id, true) // one vote, quorum is 2

	testing.SkipHeights(votingPeriodBlocks + 1)
	uassert.AbortsWithMessage(t, cur, "quorum not reached", func() {
		Execute(cross(cur), id)
	})
}

func TestExecuteTiedFails(cur realm, t *testing.T) {
	a := address("g1member_tie_a_000000000000000000000000")
	b := address("g1member_tie_b_000000000000000000000000")

	ensureMember(cur, a)
	ensureMember(cur, b)

	testing.SetRealm(testing.NewUserRealm(a))
	id := Propose(cross(cur), "x", "y", address("g1payee_f0000000000000000000000000000"), 10)
	Vote(cross(cur), id, true)

	testing.SetRealm(testing.NewUserRealm(b))
	Vote(cross(cur), id, false)

	testing.SkipHeights(votingPeriodBlocks + 1)
	uassert.AbortsWithMessage(t, cur, "proposal did not pass", func() {
		Execute(cross(cur), id)
	})
}

// Happy path: needs funds in the realm treasury. The treasury is funded here
// with testing.IssueCoins to the realm address. The address must be captured
// BEFORE any testing.SetRealm call: SetRealm switches the current realm to
// the caller's user realm, so resolving it afterwards would fund the member
// instead of the treasury.
func TestPassingProposalExecutesOnce(cur realm, t *testing.T) {
	realmAddr := unsafe.CurrentRealm().Address()
	a := address("g1member_pass_a_000000000000000000000000")
	b := address("g1member_pass_b_000000000000000000000000")
	payee := address("g1payee_pass_0000000000000000000000000000")

	ensureMember(cur, a)
	ensureMember(cur, b)

	testing.SetRealm(testing.NewUserRealm(a))
	id := Propose(cross(cur), "pay", "test payout", payee, 10)
	Vote(cross(cur), id, true)

	testing.SetRealm(testing.NewUserRealm(b))
	Vote(cross(cur), id, true)

	testing.IssueCoins(realmAddr, chain.Coins{chain.Coin{Denom: "ugnot", Amount: 100}})

	testing.SkipHeights(votingPeriodBlocks + 1)
	Execute(cross(cur), id)

	uassert.AbortsWithMessage(t, cur, "already executed", func() {
		Execute(cross(cur), id)
	})
}
