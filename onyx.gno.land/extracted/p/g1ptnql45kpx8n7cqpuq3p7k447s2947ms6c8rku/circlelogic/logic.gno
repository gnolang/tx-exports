// Package circlelogic holds the pure, stateless math for Tavern Circles,
// a rotating savings circle (ROSCA) realm on Gno.land.
//
// Everything here is deterministic integer math with no realm state, so it
// can be unit-tested in isolation and reused by other realms that need
// rotation schedules, penalty math, or ugnot formatting.
package circlelogic

import (
	"strconv"
	"strings"
)

// Denom is the only coin denomination Tavern Circles accepts.
const Denom = "ugnot"

// UgnotPerGnot is the number of ugnot in one GNOT.
const UgnotPerGnot int64 = 1000000

// Parameter bounds for a circle. They keep circles small enough to stay
// social (a ROSCA is a trust group, not a crowd) and rounds short enough
// to keep momentum.
const (
	MinContribution int64 = 1000000          // 1 GNOT
	MaxContribution int64 = 1000000000000    // 1,000,000 GNOT
	MinMembers            = 3
	MaxMembers            = 20
	MinRoundHours         = 1
	MaxRoundHours         = 720 // 30 days
	MinNameLen            = 3
	MaxNameLen            = 48
)

// PenaltyBps is the late-payment penalty in basis points (1000 = 10%).
// The penalty is paid into the circle's relief pool, which tops up pots
// that close short, so punctual members are compensated first.
const PenaltyBps int64 = 1000

// ValidParams reports whether circle parameters are acceptable, and if
// not, a human-readable reason.
func ValidParams(name string, contribution int64, memberCap int, roundHours int) (bool, string) {
	if len(name) < MinNameLen || len(name) > MaxNameLen {
		return false, "name must be 3-48 characters"
	}
	if contribution < MinContribution || contribution > MaxContribution {
		return false, "contribution must be between 1 and 1000000 GNOT"
	}
	if memberCap < MinMembers || memberCap > MaxMembers {
		return false, "member cap must be between 3 and 20"
	}
	if roundHours < MinRoundHours || roundHours > MaxRoundHours {
		return false, "round length must be between 1 and 720 hours"
	}
	return true, ""
}

// JoinCost is what a member pays to join: the first round's contribution
// plus a security bond of the same size. The bond is returned when the
// circle completes and is slashed to cover arrears on default, which is
// what makes early recipients safe to trust.
func JoinCost(contribution int64) int64 {
	return contribution * 2
}

// PotAmount is the full pot paid to one recipient per round.
func PotAmount(contribution int64, members int) int64 {
	return contribution * int64(members)
}

// RecipientIndex returns which member (by join order) receives the pot in
// the given round. Rounds are 0-based and a circle runs exactly one round
// per member, so the index is the round itself; the modulo keeps the
// function total for any input.
func RecipientIndex(round int, members int) int {
	if members <= 0 {
		return 0
	}
	return round % members
}

// Penalty returns the late penalty owed on top of arrears, rounded up so
// the relief pool never loses a fraction of an ugnot to truncation.
func Penalty(arrears int64) int64 {
	if arrears <= 0 {
		return 0
	}
	return (arrears*PenaltyBps + 9999) / 10000
}

// CatchUpDue is the total a defaulter must pay to clear arrears.
func CatchUpDue(arrears int64) int64 {
	return arrears + Penalty(arrears)
}

// SplitEqual splits amount into n equal shares, returning the per-share
// amount and the integer remainder (to be given to the first recipient so
// no ugnot is ever stranded).
func SplitEqual(amount int64, n int) (int64, int64) {
	if n <= 0 || amount <= 0 {
		return 0, amount
	}
	per := amount / int64(n)
	return per, amount - per*int64(n)
}

// Min returns the smaller of two int64 values.
func Min(a int64, b int64) int64 {
	if a < b {
		return a
	}
	return b
}

// FormatUgnot renders an ugnot amount as a GNOT string with up to six
// decimal places, trailing zeros trimmed: 1500000 -> "1.5 GNOT".
func FormatUgnot(amount int64) string {
	neg := amount < 0
	if neg {
		amount = -amount
	}
	whole := amount / UgnotPerGnot
	frac := amount % UgnotPerGnot
	s := strconv.FormatInt(whole, 10)
	if frac != 0 {
		fs := strconv.FormatInt(frac+UgnotPerGnot, 10)[1:] // zero-pad to 6
		fs = strings.TrimRight(fs, "0")
		s += "." + fs
	}
	if neg {
		s = "-" + s
	}
	return s + " GNOT"
}

// ShortAddress abbreviates a g1 address for display: g1abc...xyz9.
func ShortAddress(addr address) string {
	s := addr.String()
	if len(s) <= 13 {
		return s
	}
	return s[:7] + "..." + s[len(s)-4:]
}
