// Package schedule is a transition that fires once, at a height, or reports that it did not.
//
// The lesson it encodes comes from the keeper: a missed window is a fact to report, not an error to
// swallow. So `Missed` returns a number rather than a boolean, and `Fire` refuses a second call
// instead of collapsing two fires into one.
package schedule

import "strconv"

const (
	// NotDue means the height has not been reached.
	NotDue = "not due"
	// Due means the transition may fire now and has not.
	Due = "due"
	// Fired means it already fired.
	Fired = "fired"
)

// Transition is one scheduled step.
type Transition struct {
	Key       string
	DueHeight int64
	FiredAt   int64
}

// New records a transition. A key with no name or a due height at or below zero is refused: a
// schedule that can be satisfied by the current block is not a schedule, it is a call.
func New(key string, dueHeight int64) Transition {
	if key == "" {
		panic("a scheduled transition needs a key")
	}
	if dueHeight <= 0 {
		panic("a scheduled transition needs a due height above zero")
	}
	return Transition{Key: key, DueHeight: dueHeight}
}

// Status answers with Fired, Due or NotDue.
func (t Transition) Status(height int64) string {
	if t.FiredAt > 0 {
		return Fired
	}
	if height >= t.DueHeight {
		return Due
	}
	return NotDue
}

// Fire returns the transition with its fire height set, refusing when it is not due or already fired.
func (t Transition) Fire(height int64) Transition {
	switch t.Status(height) {
	case Fired:
		panic("already fired at height " + strconv.FormatInt(t.FiredAt, 10))
	case NotDue:
		panic("not due until height " + strconv.FormatInt(t.DueHeight, 10))
	}
	t.FiredAt = height
	return t
}

// Missed is how many windows of `window` heights have passed unfired since the due height. A fired
// transition has missed nothing; one that is not due yet has missed nothing.
//
// The first window counts from the moment it was due, so a transition due at 10 and asked about at
// 10 has missed exactly one window: the one it is standing in.
func (t Transition) Missed(height, window int64) int64 {
	if window <= 0 {
		panic("a window must be a positive number of heights")
	}
	if t.FiredAt > 0 || height < t.DueHeight {
		return 0
	}
	return 1 + (height-t.DueHeight)/window
}

// MissedMessage is the sentence a report shows, so a reader never sees a bare zero.
func (t Transition) MissedMessage(height, window int64) string {
	missed := t.Missed(height, window)
	if missed == 0 {
		return "nothing missed"
	}
	// One window is a window, not "1 windows": the sentence is read by people, and a report that
	// reads like a template gets skimmed.
	if missed == 1 {
		return "missed 1 window since height " + strconv.FormatInt(t.DueHeight, 10)
	}
	return "missed " + strconv.FormatInt(missed, 10) + " windows since height " +
		strconv.FormatInt(t.DueHeight, 10)
}
