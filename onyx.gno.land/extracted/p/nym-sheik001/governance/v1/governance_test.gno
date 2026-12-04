package governance

import (
	"testing"

	"gno.land/p/nt/uassert/v0"
)

// ---------- QuorumNeeded ----------

func TestQuorumNeededBasic(t *testing.T) {
	// Guild defaults: 40 percent, minimum 2.
	uassert.Equal(t, int64(2), QuorumNeeded(5, 40, 2))
	uassert.Equal(t, int64(4), QuorumNeeded(10, 40, 2))
	uassert.Equal(t, int64(2), QuorumNeeded(3, 40, 2))
}

func TestQuorumNeededMinimumApplies(t *testing.T) {
	// Ceiling is below the minimum, so the minimum wins.
	uassert.Equal(t, int64(2), QuorumNeeded(1, 40, 2))
	uassert.Equal(t, int64(2), QuorumNeeded(0, 40, 2))
	uassert.Equal(t, int64(5), QuorumNeeded(2, 10, 5))
}

func TestQuorumNeededRounding(t *testing.T) {
	// 6 members at 40 percent is 2.4, which rounds up to 3.
	uassert.Equal(t, int64(3), QuorumNeeded(6, 40, 2))
	// 7 members at 50 percent is 3.5, which rounds up to 4.
	uassert.Equal(t, int64(4), QuorumNeeded(7, 50, 1))
	// 100 members at 1 percent is exactly 1.
	uassert.Equal(t, int64(1), QuorumNeeded(100, 1, 1))
	// 100 percent quorum is every member.
	uassert.Equal(t, int64(5), QuorumNeeded(5, 100, 1))
	uassert.Equal(t, int64(40), QuorumNeeded(100, 40, 2))
}

func TestQuorumNeededInvalid(cur realm, t *testing.T) {
	uassert.PanicsWithMessage(t, cur, "member count cannot be negative", func() {
		QuorumNeeded(-1, 40, 2)
	})
	uassert.PanicsWithMessage(t, cur, "quorum percent must be between 1 and 100", func() {
		QuorumNeeded(5, 0, 2)
	})
	uassert.PanicsWithMessage(t, cur, "quorum percent must be between 1 and 100", func() {
		QuorumNeeded(5, 101, 2)
	})
	uassert.PanicsWithMessage(t, cur, "minimum quorum must be at least 1", func() {
		QuorumNeeded(5, 40, 0)
	})
}

// ---------- Outcome ----------

func TestOutcomePassed(t *testing.T) {
	passed, reason := Outcome(3, 0, 2)
	uassert.True(t, passed)
	uassert.Equal(t, "passed", reason)

	passed, reason = Outcome(2, 1, 2)
	uassert.True(t, passed)
	uassert.Equal(t, "passed", reason)
}

func TestOutcomeQuorumNotReached(t *testing.T) {
	// Zero participation.
	passed, reason := Outcome(0, 0, 2)
	uassert.False(t, passed)
	uassert.Equal(t, "quorum not reached", reason)

	// One vote when two are required.
	passed, reason = Outcome(1, 0, 2)
	uassert.False(t, passed)
	uassert.Equal(t, "quorum not reached", reason)
}

func TestOutcomeRejected(t *testing.T) {
	// Tied votes reject, even when quorum is met.
	passed, reason := Outcome(1, 1, 2)
	uassert.False(t, passed)
	uassert.Equal(t, "rejected", reason)

	passed, reason = Outcome(2, 2, 2)
	uassert.False(t, passed)
	uassert.Equal(t, "rejected", reason)

	// Fewer yes than no rejects.
	passed, reason = Outcome(1, 2, 2)
	uassert.False(t, passed)
	uassert.Equal(t, "rejected", reason)

	passed, reason = Outcome(0, 3, 2)
	uassert.False(t, passed)
	uassert.Equal(t, "rejected", reason)
}

func TestOutcomeInvalid(cur realm, t *testing.T) {
	uassert.PanicsWithMessage(t, cur, "vote counts cannot be negative", func() {
		Outcome(-1, 0, 2)
	})
	uassert.PanicsWithMessage(t, cur, "vote counts cannot be negative", func() {
		Outcome(0, -1, 2)
	})
	uassert.PanicsWithMessage(t, cur, "quorum must be at least 1", func() {
		Outcome(1, 0, 0)
	})
}

// ---------- Status ----------

func TestStatusCancelledAndExecuted(t *testing.T) {
	uassert.Equal(t, "cancelled", Status(true, false, 100, 50, 0, 0, 2))
	uassert.Equal(t, "executed", Status(false, true, 100, 50, 3, 0, 2))
	// Cancelled takes precedence over executed.
	uassert.Equal(t, "cancelled", Status(true, true, 100, 50, 3, 0, 2))
}

func TestStatusOpen(t *testing.T) {
	uassert.Equal(t, "open", Status(false, false, 100, 50, 0, 0, 2))
	// At exactly the deadline the window is still open.
	uassert.Equal(t, "open", Status(false, false, 100, 100, 1, 0, 2))
}

func TestStatusFailed(t *testing.T) {
	// Voting closed, too few total votes.
	uassert.Equal(t, "failed (quorum not reached)", Status(false, false, 100, 101, 1, 0, 2))
	uassert.Equal(t, "failed (quorum not reached)", Status(false, false, 100, 101, 0, 0, 2))
	// Voting closed, quorum met, but tied.
	uassert.Equal(t, "failed (rejected)", Status(false, false, 100, 101, 1, 1, 2))
	// Voting closed, quorum met, more no than yes.
	uassert.Equal(t, "failed (rejected)", Status(false, false, 100, 101, 1, 2, 2))
}

func TestStatusPassed(t *testing.T) {
	uassert.Equal(t, "passed (ready to execute)", Status(false, false, 100, 101, 3, 0, 2))
	uassert.Equal(t, "passed (ready to execute)", Status(false, false, 100, 101, 2, 1, 2))
}

func TestStatusInvalid(cur realm, t *testing.T) {
	uassert.PanicsWithMessage(t, cur, "deadline and height cannot be negative", func() {
		Status(false, false, -1, 50, 0, 0, 2)
	})
	uassert.PanicsWithMessage(t, cur, "deadline and height cannot be negative", func() {
		Status(false, false, 100, -1, 0, 0, 2)
	})
	uassert.PanicsWithMessage(t, cur, "vote counts cannot be negative", func() {
		Status(false, false, 100, 50, -1, 0, 2)
	})
	uassert.PanicsWithMessage(t, cur, "quorum must be at least 1", func() {
		Status(false, false, 100, 50, 0, 0, 0)
	})
}

// ---------- ValidateConfig ----------

func TestValidateConfigValid(t *testing.T) {
	// Guild defaults.
	ValidateConfig(40, 2, 1000)
	// Boundary values.
	ValidateConfig(1, 1, 1)
	ValidateConfig(100, 1, 1)
}

func TestValidateConfigInvalid(cur realm, t *testing.T) {
	uassert.PanicsWithMessage(t, cur, "quorum percent must be between 1 and 100", func() {
		ValidateConfig(0, 2, 1000)
	})
	uassert.PanicsWithMessage(t, cur, "quorum percent must be between 1 and 100", func() {
		ValidateConfig(101, 2, 1000)
	})
	uassert.PanicsWithMessage(t, cur, "minimum quorum must be at least 1", func() {
		ValidateConfig(40, 0, 1000)
	})
	uassert.PanicsWithMessage(t, cur, "voting period must be positive", func() {
		ValidateConfig(40, 2, 0)
	})
	uassert.PanicsWithMessage(t, cur, "voting period must be positive", func() {
		ValidateConfig(40, 2, -5)
	})
}

// ---------- Cross-function consistency ----------

// The three functions agree with each other: the quorum Status uses is
// the quorum QuorumNeeded returns, and the outcome Status reports is
// the outcome Outcome reports.
func TestFunctionsAgree(t *testing.T) {
	for _, members := range []int64{0, 1, 3, 5, 10, 100} {
		q := QuorumNeeded(members, 40, 2)
		// A proposal with quorum yes votes and no no votes passes.
		passed, _ := Outcome(q, 0, q)
		uassert.True(t, passed)
		uassert.Equal(t, "passed (ready to execute)", Status(false, false, 100, 101, q, 0, q))
		// One vote short of quorum fails.
		passed, reason := Outcome(q-1, 0, q)
		uassert.False(t, passed)
		uassert.Equal(t, "quorum not reached", reason)
		uassert.Equal(t, "failed (quorum not reached)", Status(false, false, 100, 101, q-1, 0, q))
	}
}
