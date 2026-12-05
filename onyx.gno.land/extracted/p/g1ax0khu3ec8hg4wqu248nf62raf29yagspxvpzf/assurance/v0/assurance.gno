// Package assurance is a reusable all-or-nothing pledge engine with a
// dominant-assurance bonus.
//
// A Pool collects pledges toward a goal before a deadline. If the goal is
// reached the pool is Funded. If the deadline passes first the pool Failed,
// and every pledger is owed their pledge back plus a pro-rata share of the
// organiser's bonus. Pledging is therefore a safe bet: either the project
// happens, or you get paid for having backed it.
//
// The package does pure accounting. It never holds or moves coins: the realm
// that owns a Pool does the banking and asks the Pool how much is owed to whom.
// All share math is integer and overflow-safe (128-bit multiply/divide), and
// rounding dust is returned to the organiser, so the books always balance:
//
//	sum(refunds) + organiser bonus refund == total pledged + bonus
package assurance

import (
	"errors"
	"math/bits"
	"time"

	"gno.land/p/nt/avl/v0"
)

// State of a pool at a given time.
type State int

const (
	Open   State = iota // accepting pledges
	Funded              // goal reached
	Failed              // deadline passed before the goal
)

func (s State) String() string {
	switch s {
	case Open:
		return "open"
	case Funded:
		return "funded"
	case Failed:
		return "failed"
	}
	return "unknown"
}

var (
	ErrInvalidGoal     = errors.New("assurance: goal must be positive")
	ErrInvalidBonus    = errors.New("assurance: bonus must be positive and at most the goal")
	ErrInvalidDeadline = errors.New("assurance: deadline must be in the future")
	ErrInvalidAmount   = errors.New("assurance: amount must be positive")
	ErrNotOpen         = errors.New("assurance: pool is not open")
	ErrOverGoal        = errors.New("assurance: pledge would exceed the goal")
	ErrNoPledge        = errors.New("assurance: no pledge from this address")
	ErrNotFailed       = errors.New("assurance: pool has not failed")
	ErrAlreadyClaimed  = errors.New("assurance: refund already claimed")
)

// Pool is one all-or-nothing pledge round.
type Pool struct {
	goal     int64
	bonus    int64
	deadline time.Time
	total    int64
	funded   bool
	pledges  *avl.Tree // address string -> int64
	claimed  *avl.Tree // address string -> bool
}

// New creates a pool. bonus is the organiser's dominant-assurance stake.
func New(goal, bonus int64, deadline, now time.Time) (*Pool, error) {
	if goal <= 0 {
		return nil, ErrInvalidGoal
	}
	if bonus <= 0 || bonus > goal {
		return nil, ErrInvalidBonus
	}
	if !deadline.After(now) {
		return nil, ErrInvalidDeadline
	}
	return &Pool{
		goal:     goal,
		bonus:    bonus,
		deadline: deadline,
		pledges:  avl.NewTree(),
		claimed:  avl.NewTree(),
	}, nil
}

func (p *Pool) Goal() int64           { return p.goal }
func (p *Pool) Bonus() int64          { return p.bonus }
func (p *Pool) Total() int64          { return p.total }
func (p *Pool) Deadline() time.Time   { return p.deadline }
func (p *Pool) PledgerCount() int     { return p.pledges.Size() }
func (p *Pool) Remaining() int64      { return p.goal - p.total }

// State returns the pool state at time now.
func (p *Pool) State(now time.Time) State {
	if p.funded {
		return Funded
	}
	if !now.Before(p.deadline) {
		return Failed
	}
	return Open
}

// PledgeOf returns the current pledge of an address.
func (p *Pool) PledgeOf(who address) int64 {
	v := p.pledges.Get(who.String())
	if v == nil {
		return 0
	}
	return v.(int64)
}

// Pledge records amount from who. A pledge that would overshoot the goal is
// refused, so the pool never holds more than it needs.
func (p *Pool) Pledge(who address, amount int64, now time.Time) error {
	if amount <= 0 {
		return ErrInvalidAmount
	}
	if p.State(now) != Open {
		return ErrNotOpen
	}
	if amount > p.goal-p.total {
		return ErrOverGoal
	}
	p.pledges.Set(who.String(), p.PledgeOf(who)+amount)
	p.total += amount
	if p.total == p.goal {
		p.funded = true
	}
	return nil
}

// Unpledge removes who's whole pledge while the pool is still open and
// returns the amount the caller must pay back.
func (p *Pool) Unpledge(who address, now time.Time) (int64, error) {
	if p.State(now) != Open {
		return 0, ErrNotOpen
	}
	amt := p.PledgeOf(who)
	if amt == 0 {
		return 0, ErrNoPledge
	}
	p.pledges.Remove(who.String())
	p.total -= amt
	return amt, nil
}

// BonusShare is who's share of the bonus if the pool fails (rounded down).
func (p *Pool) BonusShare(who address) int64 {
	if p.total == 0 {
		return 0
	}
	return MulDiv(p.bonus, p.PledgeOf(who), p.total)
}

// RefundOwed is what who is owed after failure: pledge + bonus share.
func (p *Pool) RefundOwed(who address, now time.Time) (int64, error) {
	if p.State(now) != Failed {
		return 0, ErrNotFailed
	}
	amt := p.PledgeOf(who)
	if amt == 0 {
		return 0, ErrNoPledge
	}
	if p.claimed.Has(who.String()) {
		return 0, ErrAlreadyClaimed
	}
	return amt + p.BonusShare(who), nil
}

// MarkRefunded records that who has been paid. Call only after RefundOwed
// succeeded and the coins were sent.
func (p *Pool) MarkRefunded(who address) {
	p.claimed.Set(who.String(), true)
}

// Refunded reports whether who already claimed a refund.
func (p *Pool) Refunded(who address) bool { return p.claimed.Has(who.String()) }

// OrganiserBonusOwed is the part of the bonus that goes back to the organiser:
// the whole bonus if the pool funded, or the rounding dust if it failed.
func (p *Pool) OrganiserBonusOwed(now time.Time) int64 {
	switch p.State(now) {
	case Funded:
		return p.bonus
	case Failed:
		var paid int64
		p.pledges.Iterate("", "", func(k string, v any) bool {
			paid += MulDiv(p.bonus, v.(int64), p.total)
			return false
		})
		return p.bonus - paid
	}
	return 0
}

// Pledgers iterates all pledges in address order. Return true to stop.
func (p *Pool) Pledgers(cb func(who address, amount int64) bool) {
	p.pledges.Iterate("", "", func(k string, v any) bool {
		return cb(address(k), v.(int64))
	})
}

// MulDiv returns a*b/c rounded down, using a 128-bit intermediate so it never
// overflows. Requires a, b >= 0, c > 0 and a*b/c to fit in an int64.
func MulDiv(a, b, c int64) int64 {
	if a < 0 || b < 0 || c <= 0 {
		panic("assurance: MulDiv needs a, b >= 0 and c > 0")
	}
	hi, lo := bits.Mul64(uint64(a), uint64(b))
	if hi >= uint64(c) {
		panic("assurance: MulDiv overflow")
	}
	q, _ := bits.Div64(hi, lo, uint64(c))
	if q > 1<<63-1 {
		panic("assurance: MulDiv overflow")
	}
	return int64(q)
}
