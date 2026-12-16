package hireling

// CanExit reports whether a voucher or owner entry may be withdrawn (PRD F2):
// now >= unlockAt, and no open job has a sequence number <= watermark.
// watermark is the agent's accept sequence when the unbond was requested.
// Sequence numbers start at 1, so watermark 0 never blocks. oldestOpen is only
// read when hasOpen is true. After a ban the realm passes unlockAt = 0 for
// vouchers; for owner entries it passes hasOpen = false.
func CanExit(now, unlockAt int64, watermark uint64, hasOpen bool, oldestOpen uint64) bool {
	if now < unlockAt {
		return false
	}
	return !(hasOpen && oldestOpen <= watermark)
}
