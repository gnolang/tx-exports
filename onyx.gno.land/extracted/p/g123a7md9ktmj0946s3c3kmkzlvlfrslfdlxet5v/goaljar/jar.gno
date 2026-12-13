// Package goaljar implements the GoalJar savings-jar state machine.
//
// A jar is created by a creator with a name, a target amount and a
// deadline (block height). Anyone may chip in while the jar is open.
// The pot then has exactly two exits, enforced here:
//
//   - Goal reached (total chipped in >= target): the creator, and only
//     the creator, may release the whole pot.
//   - Deadline passed with the goal missed: every contributor may
//     refund exactly their own total contribution, once.
//
// The package is pure: it knows nothing about the chain. Callers pass
// the current block height in, amounts are plain int64 values (the
// realm layer uses ugnot), and addresses are opaque strings. All rule
// violations are reported as errors; the realm layer turns them into
// aborts.
package goaljar

import (
	"errors"
	"strings"
)

// Sentinel errors returned by the state machine. The realm layer
// panics with these, so their messages are user-visible on chain.
var (
	ErrEmptyName         = errors.New("goaljar: name must not be empty")
	ErrEmptyCreator      = errors.New("goaljar: creator must not be empty")
	ErrInvalidTarget     = errors.New("goaljar: target must be positive")
	ErrInvalidDeadline   = errors.New("goaljar: deadline must be in the future")
	ErrInvalidAmount     = errors.New("goaljar: amount must be positive")
	ErrEmptyContributor  = errors.New("goaljar: contributor must not be empty")
	ErrAlreadyReleased   = errors.New("goaljar: jar already released")
	ErrJarClosed         = errors.New("goaljar: jar is closed for contributions (deadline passed)")
	ErrNotCreator        = errors.New("goaljar: only the creator can release the pot")
	ErrGoalNotReached    = errors.New("goaljar: goal not reached yet")
	ErrGoalReached       = errors.New("goaljar: goal was reached, refunds are not available")
	ErrDeadlineNotPassed = errors.New("goaljar: deadline has not passed yet")
	ErrNoContribution    = errors.New("goaljar: no contribution to refund")
	ErrAlreadyRefunded   = errors.New("goaljar: contribution already refunded")
)

// Jar is a single savings jar. The zero value is not usable; call
// NewJar.
type Jar struct {
	id       int
	name     string
	creator  string
	target   int64 // in the realm's smallest unit (ugnot)
	deadline int64 // block height; chip-ins close at this height
	released bool

	raised   int64 // gross total chipped in
	refunded int64 // gross total refunded out

	contributions map[string]int64 // contributor -> gross chipped in
	refundedBy    map[string]bool  // contributor -> already refunded
	contributors  []string         // contributor addresses, first-chip-in order
}

// NewJar creates a jar. The deadline must be strictly after the
// current height, and the target must be positive.
func NewJar(id int, name, creator string, target, deadline, now int64) (*Jar, error) {
	if strings.TrimSpace(name) == "" {
		return nil, ErrEmptyName
	}
	if creator == "" {
		return nil, ErrEmptyCreator
	}
	if target <= 0 {
		return nil, ErrInvalidTarget
	}
	if deadline <= now {
		return nil, ErrInvalidDeadline
	}
	return &Jar{
		id:            id,
		name:          name,
		creator:       creator,
		target:        target,
		deadline:      deadline,
		contributions: make(map[string]int64),
		refundedBy:    make(map[string]bool),
	}, nil
}

// ChipIn records a contribution of amount from contributor at height
// now. The jar must be open: not released and strictly before the
// deadline. Chipping in past the target is allowed; the excess stays
// in the pot.
func (j *Jar) ChipIn(contributor string, amount, now int64) error {
	if j.released {
		return ErrAlreadyReleased
	}
	if now >= j.deadline {
		return ErrJarClosed
	}
	if contributor == "" {
		return ErrEmptyContributor
	}
	if amount <= 0 {
		return ErrInvalidAmount
	}
	if _, seen := j.contributions[contributor]; !seen {
		j.contributors = append(j.contributors, contributor)
	}
	j.contributions[contributor] += amount
	j.raised += amount
	return nil
}

// Release marks the jar released and returns the pot (everything
// chipped in, minus any refunds — refunds are impossible once the
// goal is reached, so the pot is the gross total in practice).
// Only the creator may release, and only once the goal is reached.
// Releasing stays possible after the deadline if the goal was met.
func (j *Jar) Release(caller string, now int64) (int64, error) {
	if j.released {
		return 0, ErrAlreadyReleased
	}
	if caller != j.creator {
		return 0, ErrNotCreator
	}
	if !j.GoalReached() {
		return 0, ErrGoalNotReached
	}
	j.released = true
	return j.Pot(), nil
}

// Refund returns contributor's own total contribution and marks it
// refunded. Refunds open only once the deadline has passed with the
// goal missed, and each contributor can refund at most once.
func (j *Jar) Refund(contributor string, now int64) (int64, error) {
	if j.released {
		return 0, ErrAlreadyReleased
	}
	if j.GoalReached() {
		return 0, ErrGoalReached
	}
	if now < j.deadline {
		return 0, ErrDeadlineNotPassed
	}
	amount, ok := j.contributions[contributor]
	if !ok || amount == 0 {
		return 0, ErrNoContribution
	}
	if j.refundedBy[contributor] {
		return 0, ErrAlreadyRefunded
	}
	j.refundedBy[contributor] = true
	j.refunded += amount
	return amount, nil
}

// ID returns the jar's identifier within its realm.
func (j *Jar) ID() int { return j.id }

// Name returns the jar's display name.
func (j *Jar) Name() string { return j.name }

// Creator returns the address that created the jar and alone may
// release the pot.
func (j *Jar) Creator() string { return j.creator }

// Target returns the goal amount.
func (j *Jar) Target() int64 { return j.target }

// Deadline returns the block height at which chip-ins close.
func (j *Jar) Deadline() int64 { return j.deadline }

// Raised returns the gross total chipped in (before refunds).
func (j *Jar) Raised() int64 { return j.raised }

// RefundedTotal returns the gross total refunded out so far.
func (j *Jar) RefundedTotal() int64 { return j.refunded }

// Pot returns what is currently in the jar: raised minus refunded.
func (j *Jar) Pot() int64 { return j.raised - j.refunded }

// Released reports whether the pot has been released to the creator.
func (j *Jar) Released() bool { return j.released }

// GoalReached reports whether the gross total chipped in has met the
// target.
func (j *Jar) GoalReached() bool { return j.raised >= j.target }

// Expired reports whether the deadline has passed at height now with
// the goal missed — the state in which refunds are open.
func (j *Jar) Expired(now int64) bool {
	return !j.released && !j.GoalReached() && now >= j.deadline
}

// Status returns a short machine-readable state for height now:
// "open", "funded" (goal reached, awaiting release), "released" or
// "expired" (deadline passed, goal missed, refunds open).
func (j *Jar) Status(now int64) string {
	switch {
	case j.released:
		return "released"
	case j.GoalReached():
		return "funded"
	case now >= j.deadline:
		return "expired"
	default:
		return "open"
	}
}

// ContributionOf returns the gross amount contributor has chipped in
// (0 if they never did). It stays at the historical amount even after
// a refund; use RefundableOf for what can still be taken back.
func (j *Jar) ContributionOf(contributor string) int64 {
	return j.contributions[contributor]
}

// RefundableOf returns what contributor could still refund right now
// at height now, ignoring whether refunds are currently open.
func (j *Jar) RefundableOf(contributor string) int64 {
	if j.refundedBy[contributor] {
		return 0
	}
	return j.contributions[contributor]
}

// IsRefunded reports whether contributor has already taken a refund.
func (j *Jar) IsRefunded(contributor string) bool {
	return j.refundedBy[contributor]
}

// Contributors returns the contributor addresses in first-chip-in
// order. The returned slice is a copy.
func (j *Jar) Contributors() []string {
	out := make([]string, len(j.contributors))
	copy(out, j.contributors)
	return out
}

// ProgressPercent returns floor(raised * 100 / target). It can
// exceed 100 when a jar is over-funded.
func (j *Jar) ProgressPercent() int64 {
	return j.raised * 100 / j.target
}

// ProgressBar renders a unicode progress bar of the given width:
// filled blocks for the (capped) progress, light blocks for the
// remainder. Example at 25% with width 20: "█████░░░░░░░░░░░░░░░".
func (j *Jar) ProgressBar(width int) string {
	if width <= 0 {
		return ""
	}
	filled := int(j.ProgressPercent()) * width / 100
	if filled > width {
		filled = width
	}
	if filled < 0 {
		filled = 0
	}
	return strings.Repeat("█", filled) + strings.Repeat("░", width-filled)
}
