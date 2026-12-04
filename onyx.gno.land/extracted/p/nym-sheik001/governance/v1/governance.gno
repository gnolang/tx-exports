// Package governance is a small, stateless library of deterministic
// governance calculations for Gno realms. It holds no state, imports no
// realm, and makes no assumption about the caller, the treasury, or
// membership. Any realm can import it and call these functions with
// explicit inputs; the realm keeps its own storage, authorization, and
// payout logic.
//
// The functions mirror the governance rules used by the Guild realm
// (gno.land/r/nym-sheik001/guild3) so that other realms can reuse the
// same quorum, outcome, and status semantics without copying the code.
//
// All functions panic on invalid input (negative counts, a percent
// outside 1..100, a quorum below 1, or a non-positive voting period)
// with a message naming the bad input. Callers that need a checked
// result should validate first with ValidateConfig.
//
// Version: v1. The path is immutable once published; breaking changes
// go in a new versioned path (for example, .../governance/v2).
package governance

// QuorumNeeded returns the number of votes required for a proposal to
// reach quorum: max(minQuorum, ceil(memberCount*percent/100)).
//
// For example, with 5 members, percent 40, and minQuorum 2, the quorum
// is 2. With 10 members it is 4. With 0 members the minimum applies,
// so the quorum is minQuorum.
//
// It panics if memberCount is negative, percent is outside 1..100, or
// minQuorum is below 1.
func QuorumNeeded(memberCount, percent, minQuorum int64) int64 {
	if memberCount < 0 {
		panic("member count cannot be negative")
	}
	if percent < 1 || percent > 100 {
		panic("quorum percent must be between 1 and 100")
	}
	if minQuorum < 1 {
		panic("minimum quorum must be at least 1")
	}
	q := (memberCount*percent + 99) / 100
	if q < minQuorum {
		q = minQuorum
	}
	return q
}

// Outcome reports whether a proposal passes, given the yes and no vote
// tallies and the quorum that was required. It returns (true, "passed")
// only when quorum is met and yes strictly exceeds no. Otherwise it
// returns false with a reason:
//
//   - "quorum not reached": yes+no is below quorum.
//   - "rejected": quorum is met but yes does not exceed no (tied votes
//     and fewer yes than no both reject).
//
// It panics if yes or no is negative, or if quorum is below 1.
func Outcome(yes, no, quorum int64) (passed bool, reason string) {
	if yes < 0 || no < 0 {
		panic("vote counts cannot be negative")
	}
	if quorum < 1 {
		panic("quorum must be at least 1")
	}
	if yes+no < quorum {
		return false, "quorum not reached"
	}
	if yes <= no {
		return false, "rejected"
	}
	return true, "passed"
}

// Status returns the human-readable status of a proposal from explicit
// inputs, using the same rules as the Guild realm:
//
//   - "cancelled": the proposal was cancelled.
//   - "executed": the proposal was already executed.
//   - "open": the current height is at or before the voting deadline.
//   - "failed (quorum not reached)": voting closed with fewer total
//     votes than quorum.
//   - "failed (rejected)": voting closed with quorum met but yes not
//     exceeding no.
//   - "passed (ready to execute)": voting closed, quorum met, and yes
//     strictly exceeds no.
//
// It panics if deadline or height is negative, if yes or no is
// negative, or if quorum is below 1.
func Status(cancelled, executed bool, deadline, height, yes, no, quorum int64) string {
	if deadline < 0 || height < 0 {
		panic("deadline and height cannot be negative")
	}
	if yes < 0 || no < 0 {
		panic("vote counts cannot be negative")
	}
	if quorum < 1 {
		panic("quorum must be at least 1")
	}
	switch {
	case cancelled:
		return "cancelled"
	case executed:
		return "executed"
	case height <= deadline:
		return "open"
	case yes+no < quorum:
		return "failed (quorum not reached)"
	case yes <= no:
		return "failed (rejected)"
	default:
		return "passed (ready to execute)"
	}
}

// ValidateConfig panics if a governance configuration is invalid, so a
// realm can check its parameters once (for example, at deployment) and
// fail loudly instead of governing with a broken rule. The rules are:
//
//   - percent must be between 1 and 100.
//   - minQuorum must be at least 1.
//   - votingPeriod must be positive (in blocks).
func ValidateConfig(percent, minQuorum, votingPeriod int64) {
	if percent < 1 || percent > 100 {
		panic("quorum percent must be between 1 and 100")
	}
	if minQuorum < 1 {
		panic("minimum quorum must be at least 1")
	}
	if votingPeriod <= 0 {
		panic("voting period must be positive")
	}
}
