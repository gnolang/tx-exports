// Package rosca holds the pure rotating-savings-circle (chama/upatu) rules:
// parameter validation and payout math with no banker access and no state.
//
// The stateful realm at gno.land/r/<addr>/upatu is a thin wrapper around this
// package: it owns storage, coin movement and events, and delegates every
// rule decision here so other realms can reuse the same economics.
package rosca

import "strings"

// ValidateParams returns "" when the parameters are usable, or a human-readable
// rejection reason the caller should panic with.
func ValidateParams(name string, contribution int64, maxMembers int, deposit int64, roundDays int) string {
	if strings.TrimSpace(name) == "" {
		return "upatu: circle name is empty"
	}
	if len(name) > 64 {
		return "upatu: circle name too long (max 64)"
	}
	if contribution <= 0 {
		return "upatu: contribution must be positive"
	}
	if maxMembers < 2 || maxMembers > 50 {
		return "upatu: maxMembers must be between 2 and 50"
	}
	if deposit < 0 {
		return "upatu: deposit cannot be negative"
	}
	if roundDays < 1 || roundDays > 365 {
		return "upatu: roundDays must be between 1 and 365"
	}
	return ""
}

// AllPaid reports whether every member has contributed this round.
// An empty slice is never "all paid" — a round needs at least one member.
func AllPaid(contributed []bool) bool {
	if len(contributed) == 0 {
		return false
	}
	for _, paid := range contributed {
		if !paid {
			return false
		}
	}
	return true
}

// PaidCount counts members who have contributed this round.
func PaidCount(contributed []bool) int {
	n := 0
	for _, paid := range contributed {
		if paid {
			n++
		}
	}
	return n
}

// PotFor is the pot size for `paid` members at the fixed share.
func PotFor(contribution int64, paid int) int64 {
	return contribution * int64(paid)
}

// NextRecipient is the index of the member who receives the next payout:
// strictly join order, advancing by one each round, wrapping forever until
// the circle completes.
func NextRecipient(payoutIndex int, memberCount int) int {
	if memberCount <= 0 {
		return -1
	}
	return payoutIndex % memberCount
}

// DeadlinePassed reports whether `nowUnix` has reached `deadlineUnix`.
// A zero deadline (not started yet) never passes.
func DeadlinePassed(nowUnix int64, deadlineUnix int64) bool {
	return deadlineUnix > 0 && nowUnix >= deadlineUnix
}

// ProgressBasisPoints is paid/total as basis points (10000 = 100%), for
// progress bars without floating point.
func ProgressBasisPoints(paid int, total int) int {
	if total <= 0 {
		return 0
	}
	return paid * 10000 / total
}
