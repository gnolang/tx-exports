package susucircle

// A member's reliability is built from every contribution they owed:
//
//   - on time: paid before the round's deadline
//   - late:    paid after the deadline, but before the round was resolved
//   - default: had not paid when an overdue round was resolved
//
// The score is a percentage where an on-time payment is worth a full point,
// a late one half a point and a default nothing. In a real susu this is the
// reputation everyone already keeps in their heads; here it follows an
// address from circle to circle, so an organiser can check it before
// sending an invite.

// NoScore is returned for an address with no payment history yet.
const NoScore = -1

// ReliabilityScore returns 0..100, or NoScore when there is no history.
// Negative counts are treated as zero.
func ReliabilityScore(onTime, late, defaulted int) int {
	onTime, late, defaulted = nonNeg(onTime), nonNeg(late), nonNeg(defaulted)
	total := onTime + late + defaulted
	if total == 0 {
		return NoScore
	}
	// Work in half points to stay in integers: on time = 2, late = 1.
	return (2*onTime + late) * 100 / (2 * total)
}

// ReliabilityBadge is a short label for a score, for tables and profiles.
func ReliabilityBadge(score int) string {
	switch {
	case score == NoScore:
		return "🆕 new"
	case score >= 90:
		return "🟢 " + itoa(score) + "%"
	case score >= 60:
		return "🟡 " + itoa(score) + "%"
	}
	return "🔴 " + itoa(score) + "%"
}

func nonNeg(n int) int {
	if n < 0 {
		return 0
	}
	return n
}
