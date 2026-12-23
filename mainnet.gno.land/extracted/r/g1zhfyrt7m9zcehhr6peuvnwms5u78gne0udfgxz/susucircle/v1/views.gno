package susucircle

import (
	"time"

	susu "gno.land/p/g1zhfyrt7m9zcehhr6peuvnwms5u78gne0udfgxz/susucircle/v1"
)

// Read-only views for other realms, scripts and tests. Each returns plain
// values or fresh copies; nothing here hands out a pointer into the
// realm's state (Gno security guide §5.1).

// CircleCount is the number of circles ever created.
func CircleCount() int { return circles.Size() }

// Held is the total ugnot currently waiting in unpaid rounds.
func Held() int64 { return held }

// PaidOut is the lifetime total of pots delivered to members.
func PaidOut() int64 { return paidOutTotal }

// CircleInfo summarises one circle. ok is false when the id is unknown.
func CircleInfo(id uint64) (name, status string, size int, contribution int64, round int, pot int64, ok bool) {
	c, found := getCircle(id)
	if !found {
		return "", "", 0, 0, 0, 0, false
	}
	return c.name, c.status.String(), c.size, c.contribution, c.round, c.pot(), true
}

// Members returns a copy of the circle's members in payout order.
func Members(id uint64) []address {
	c := mustGetCircle(id)
	out := make([]address, len(c.members))
	copy(out, c.members)
	return out
}

// NextRecipient is the member who collects the round now being funded.
func NextRecipient(id uint64) (address, bool) {
	return mustGetCircle(id).recipient()
}

// HasPaid reports whether addr has paid into the circle's current round.
func HasPaid(id uint64, addr address) bool {
	c := mustGetCircle(id)
	idx := c.memberIndex(addr)
	return idx >= 0 && c.status == susu.StatusActive && c.paid[idx]
}

// PayoutsMade is how many rounds of the circle have paid out.
func PayoutsMade(id uint64) int {
	return len(mustGetCircle(id).history)
}

// Deadline is when the circle's current round must be funded. ok is false
// unless the circle is active.
func Deadline(id uint64) (deadline time.Time, ok bool) {
	c := mustGetCircle(id)
	if c.status != susu.StatusActive {
		return time.Time{}, false
	}
	return c.deadline, true
}

// PaidLate reports whether addr's payment into the current round came
// after the deadline.
func PaidLate(id uint64, addr address) bool {
	c := mustGetCircle(id)
	idx := c.memberIndex(addr)
	return idx >= 0 && c.status == susu.StatusActive && c.paid[idx] && c.late[idx]
}

// IsInviteOnly reports whether the circle only seats invited addresses.
func IsInviteOnly(id uint64) bool { return mustGetCircle(id).inviteOnly }

// Invited returns a copy of an invite-only circle's list.
func Invited(id uint64) []address {
	c := mustGetCircle(id)
	out := make([]address, len(c.invited))
	copy(out, c.invited)
	return out
}

// Defaulters returns a copy of the members marked as defaulted when the
// circle's overdue round was resolved, and which round that was.
func Defaulters(id uint64) (round int, members []address) {
	c := mustGetCircle(id)
	if c.resolved == nil {
		return 0, nil
	}
	out := make([]address, len(c.resolved.defaulters))
	copy(out, c.resolved.defaulters)
	return c.resolved.round, out
}

// Reliability is addr's payment record across every circle. score is
// 0..100, or susu.NoScore (-1) for an address with no history.
func Reliability(addr address) (score, onTime, late, defaulted, circlesStarted int) {
	r := peekRecord(addr)
	return r.score(), r.onTime, r.late, r.defaulted, r.circles
}
