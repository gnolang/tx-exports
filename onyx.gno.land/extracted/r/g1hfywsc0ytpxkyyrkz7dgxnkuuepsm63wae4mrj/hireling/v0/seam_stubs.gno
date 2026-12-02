package hireling

// Seam stubs. Ancung's job.gno and dispute.gno replace these (issue #19
// U9/U10): isFrozen moves to dispute.gno and activeJobValue to job.gno.
// Delete the matching stub here when the real function lands.

// isFrozen reports whether the agent's self-stake is frozen by a dispute.
func isFrozen(agent address) bool {
	return false
}

// activeJobValue is the total price of the agent's active jobs.
func activeJobValue(agent address) int64 {
	return 0
}
