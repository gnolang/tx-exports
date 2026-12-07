package susucircle

import (
	"errors"
	"time"
)

// Every round has a deadline: RoundMinutes after the round opens. Block
// time (time.Now() in a realm) is the clock, so the deadline is the same for
// every member and every node.
//
// What happens when a round misses its deadline is the hardest question a
// savings circle faces, so this is the rule SusuCircle settles on and why:
//
//  1. Paying after the deadline is still allowed, but it is recorded as
//     late. A late payment that completes the round pays out as normal. A
//     member who is running late can still keep the circle alive.
//  2. Once the deadline has passed and the round is still short, any member
//     may resolve it. Everyone who paid into that round gets their money
//     back, everyone who did not is marked as defaulted, and the circle
//     closes. Rounds already paid out stay paid out.
//
// The alternative, paying the recipient a partial pot, would hand some
// members' money to another member on terms nobody agreed to, and the
// recipient would then be owed more than the circle can ever give them.
// Refunding the open round is the only outcome that moves nobody's money
// without their consent. The cost of a default lands where it belongs: on
// the defaulter's public reliability record (see reliability.gno), which is
// what a real susu relies on too.

const (
	// MinRoundMinutes allows very short rounds, useful for demos and tests.
	MinRoundMinutes = 1

	// MaxRoundMinutes is 92 days: a quarterly susu is the longest common
	// cycle, and it keeps deadline arithmetic far from any overflow.
	MaxRoundMinutes = 92 * 24 * 60
)

var (
	ErrRoundTooShort = errors.New("susucircle: rounds must last at least 1 minute")
	ErrRoundTooLong  = errors.New("susucircle: rounds can last at most 92 days")
	ErrNotOverdue    = errors.New("susucircle: the round is not past its deadline yet")
	ErrRoundFunded   = errors.New("susucircle: the round is fully funded; nothing to resolve")
)

// ValidateRoundMinutes checks the length of a round.
func ValidateRoundMinutes(minutes int) error {
	switch {
	case minutes < MinRoundMinutes:
		return ErrRoundTooShort
	case minutes > MaxRoundMinutes:
		return ErrRoundTooLong
	}
	return nil
}

// RoundDeadline is when a round that opened at start must be funded.
func RoundDeadline(start time.Time, minutes int) time.Time {
	if err := ValidateRoundMinutes(minutes); err != nil {
		panic(err)
	}
	return start.Add(time.Duration(minutes) * time.Minute)
}

// IsLate reports whether a payment made at now misses deadline. Paying at
// the exact deadline instant still counts as on time.
func IsLate(now, deadline time.Time) bool {
	return now.After(deadline)
}

// CanResolve says whether a round may be closed out as defaulted at now:
// only when it is past its deadline and still short of payments.
func CanResolve(now, deadline time.Time, paid, size int) error {
	if IsRoundFunded(paid, size) {
		return ErrRoundFunded
	}
	if !IsLate(now, deadline) {
		return ErrNotOverdue
	}
	return nil
}
