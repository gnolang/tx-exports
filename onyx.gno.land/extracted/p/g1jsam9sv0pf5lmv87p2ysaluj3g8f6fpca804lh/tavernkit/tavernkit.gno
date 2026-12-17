package tavernkit

import "strconv"

// Quest lifecycle statuses used by the tavernescrow realm.
const (
	StatusOpen      = "open"
	StatusClaimed   = "claimed"
	StatusSubmitted = "submitted"
	StatusPaid      = "paid"
	StatusRefunded  = "refunded"
	StatusDisputed  = "disputed"
	StatusResolved  = "resolved"
)

// IdKey zero-pads quest ids so avl.Tree iteration stays chronological.
func IdKey(id int64) string {
	s := strconv.FormatInt(id, 10)
	for len(s) < 20 {
		s = "0" + s
	}
	return s
}

// FormatUgnot renders micro-gnot amounts as human GNOT with 6 decimals.
func FormatUgnot(amount int64) string {
	if amount < 0 {
		return "invalid"
	}
	whole := amount / 1_000_000
	frac := amount % 1_000_000
	fs := strconv.FormatInt(frac, 10)
	for len(fs) < 6 {
		fs = "0" + fs
	}
	return strconv.FormatInt(whole, 10) + "." + fs + " GNOT"
}

// ValidStatus reports whether s is a known quest status.
func ValidStatus(s string) bool {
	switch s {
	case StatusOpen, StatusClaimed, StatusSubmitted, StatusPaid, StatusRefunded, StatusDisputed, StatusResolved:
		return true
	default:
		return false
	}
}
