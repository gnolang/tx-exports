// Package ledger is the Sway standard: a small, reusable record of who holds
// votes in a DAO and who has handed their votes to whom.
//
// A DAO keeps one Ledger in its own realm and changes power only through it.
// The ledger can refuse a change that would let one member pass proposals
// alone (the optional guard), and it can answer "what if" questions without
// changing anything.
package ledger

import (
	"errors"

	"gno.land/p/g18pt48gtsxdrhdveuq7yay2nsacf35gpledwlmg/sway/power"
)

// MaxMembers keeps the ledger small enough to analyse cheaply on chain.
const MaxMembers = 200

// Ledger holds members, their own votes, and hand-overs.
type Ledger struct {
	order      []string
	weights    map[string]int64
	deleg      map[string]string
	Threshold  power.Threshold
	SmallGroup int
	Guard      bool // when true, refuse changes that would turn the verdict Red
}

// New creates an empty ledger with a pass rule (more than Num/Den of all votes).
func New(th power.Threshold, smallGroup int, guard bool) *Ledger {
	return &Ledger{
		weights:    map[string]int64{},
		deleg:      map[string]string{},
		Threshold:  th,
		SmallGroup: smallGroup,
		Guard:      guard,
	}
}

// ValidID accepts plain names and addresses: letters, digits, '_' and '-', 1 to 64 chars.
func ValidID(id string) bool {
	if len(id) == 0 || len(id) > 64 {
		return false
	}
	for _, c := range id {
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c == '-'
		if !ok {
			return false
		}
	}
	return true
}

// IsMember reports whether id is in the ledger.
func (l *Ledger) IsMember(id string) bool {
	_, ok := l.weights[id]
	return ok
}

// SetWeight adds a member or changes its own votes.
func (l *Ledger) SetWeight(id string, w int64) error {
	if !ValidID(id) {
		return errors.New("invalid member id")
	}
	if w < 0 {
		return errors.New("votes cannot be negative")
	}
	if !l.IsMember(id) && len(l.order) >= MaxMembers {
		return errors.New("ledger is full")
	}
	before := l.Analyze()
	old, existed := l.weights[id]
	if !existed {
		l.order = append(l.order, id)
	}
	l.weights[id] = w
	// The guard only blocks a change that moves a Green or Amber ledger to Red.
	// (A brand-new ledger is Grey, and a one-member ledger is Red by nature.)
	if l.Guard && before.Verdict != power.Red && before.Verdict != power.Grey && l.Analyze().Verdict == power.Red {
		if existed {
			l.weights[id] = old
		} else {
			delete(l.weights, id)
			l.order = l.order[:len(l.order)-1]
		}
		return errors.New("guard: this change would let one member pass proposals alone")
	}
	return nil
}

// Delegate hands all of from's votes to to.
func (l *Ledger) Delegate(from, to string) error {
	if !l.IsMember(from) || !l.IsMember(to) {
		return errors.New("both sides must be members")
	}
	if from == to {
		l.Undelegate(from)
		return nil
	}
	before := l.Analyze()
	prev, had := l.deleg[from]
	l.deleg[from] = to
	after := l.Analyze()
	undo := func() {
		if had {
			l.deleg[from] = prev
		} else {
			delete(l.deleg, from)
		}
	}
	if after.Verdict == power.Grey && before.Verdict != power.Grey {
		undo()
		return errors.New("refused: " + after.Reason)
	}
	if l.Guard && after.Verdict == power.Red && before.Verdict != power.Red {
		undo()
		return errors.New("guard: this hand-over would let " + after.Controllers[0].ID + " pass proposals alone")
	}
	return nil
}

// Undelegate takes from's votes back.
func (l *Ledger) Undelegate(from string) {
	delete(l.deleg, from)
}

// Holders returns a copy of the members and their own votes, in join order.
func (l *Ledger) Holders() []power.Holder {
	out := make([]power.Holder, 0, len(l.order))
	for _, id := range l.order {
		out = append(out, power.Holder{ID: id, Weight: l.weights[id]})
	}
	return out
}

// Delegations returns a copy of the hand-overs.
func (l *Ledger) Delegations() map[string]string {
	out := map[string]string{}
	for _, id := range l.order {
		if to, ok := l.deleg[id]; ok {
			out[id] = to
		}
	}
	return out
}

// Analyze returns the current result.
func (l *Ledger) Analyze() power.Result {
	return power.Analyze(l.Holders(), l.deleg, l.Threshold, l.SmallGroup)
}

// WhatIfDelegate shows the result before and after a hand-over, without changing anything.
func (l *Ledger) WhatIfDelegate(from, to string) (before, after power.Result) {
	before = l.Analyze()
	d := l.Delegations()
	if from == to {
		delete(d, from)
	} else {
		d[from] = to
	}
	after = power.Analyze(l.Holders(), d, l.Threshold, l.SmallGroup)
	return before, after
}
