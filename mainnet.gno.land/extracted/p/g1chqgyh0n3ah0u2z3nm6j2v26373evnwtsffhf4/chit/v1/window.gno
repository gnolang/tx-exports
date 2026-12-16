package chit

import "math"

// DisputeWindow is how long, in seconds, a channel stays settleable after it
// ends, so a provider can still present a later receipt than the one the
// owner submitted when closing.
const DisputeWindow = 24 * 60 * 60

// End returns the moment (unix seconds) a channel ends: closedAt if the owner
// closed it before expiry, otherwise expiresAt. closedAt 0 means the channel
// was not closed. Receipts carry no time, so a realm cannot refuse one signed
// after End: an honest agent stops signing, and a provider stops serving, at End.
func End(expiresAt, closedAt int64) int64 {
	if closedAt > 0 && closedAt < expiresAt {
		return closedAt
	}
	return expiresAt
}

// Deadline returns the moment a channel stops being settleable: DisputeWindow
// after its End. A settle is valid while now < Deadline; the owner reclaims
// from Deadline on, so the two never overlap.
func Deadline(expiresAt, closedAt int64) int64 {
	end := End(expiresAt, closedAt)
	if end > math.MaxInt64-DisputeWindow {
		return math.MaxInt64
	}
	return end + DisputeWindow
}

// Acceptable reports whether a provider may still accept a receipt at now
// (unix seconds) on a channel that ends at end (see End),
// keeping margin seconds before it.
func Acceptable(now, end, margin int64) bool {
	if now >= end {
		return false
	}
	if margin < 0 {
		margin = 0
	}
	// end > now, so the difference fits in uint64 even at the int64 extremes
	return uint64(end)-uint64(now) > uint64(margin)
}
