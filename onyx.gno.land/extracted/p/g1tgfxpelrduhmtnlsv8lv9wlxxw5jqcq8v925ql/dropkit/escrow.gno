package dropkit

import (
	"errors"
	"time"
)

// EscrowState is the lifecycle of a bounty escrow.
type EscrowState int

const (
	EscrowOpen     EscrowState = iota // funded, accepting drops
	EscrowAwarded                     // a winning drop is chosen, reward not yet claimed
	EscrowPaid                        // reward claimed by the winning source
	EscrowRefunded                    // deadline passed with no award, funder took it back
)

func (s EscrowState) String() string {
	switch s {
	case EscrowOpen:
		return "open"
	case EscrowAwarded:
		return "awarded"
	case EscrowPaid:
		return "paid"
	case EscrowRefunded:
		return "refunded"
	}
	return "unknown"
}

var (
	ErrNotFunder     = errors.New("only the bounty funder can do this")
	ErrNotOpen       = errors.New("bounty is not open")
	ErrNotAwarded    = errors.New("bounty has not been awarded")
	ErrExpired       = errors.New("bounty deadline has passed")
	ErrNotExpired    = errors.New("bounty deadline has not passed yet")
	ErrBadAmount     = errors.New("bounty amount must be positive")
	ErrBadDeadline   = errors.New("deadline must be in the future")
	ErrClaimTooEarly = errors.New("claim window not reached")
)

// AwardGrace is how long after the deadline the funder may still award a
// drop that arrived before the deadline. After that, only a refund is
// possible. It stops a funder from sitting on submissions forever.
const AwardGrace = 72 * time.Hour

// Escrow tracks who funded a bounty, how much, and what may happen next.
// It never moves coins: the realm calls the banker only after a method
// here returns nil.
type Escrow struct {
	Funder   address
	Amount   int64 // in ugnot
	Deadline time.Time
	State    EscrowState
	Winner   string // realm-defined reference to the winning drop
}

// NewEscrow validates and returns an open escrow.
func NewEscrow(funder address, amount int64, deadline, now time.Time) (*Escrow, error) {
	if amount <= 0 {
		return nil, ErrBadAmount
	}
	if !deadline.After(now) {
		return nil, ErrBadDeadline
	}
	return &Escrow{Funder: funder, Amount: amount, Deadline: deadline, State: EscrowOpen}, nil
}

// AcceptsDrops reports whether a new drop can still be attached.
func (e *Escrow) AcceptsDrops(now time.Time) bool {
	return e.State == EscrowOpen && now.Before(e.Deadline)
}

// Award picks the winning drop. Only the funder, only while open, and only
// before Deadline+AwardGrace.
func (e *Escrow) Award(caller address, winner string, now time.Time) error {
	if caller != e.Funder {
		return ErrNotFunder
	}
	if e.State != EscrowOpen {
		return ErrNotOpen
	}
	if now.After(e.Deadline.Add(AwardGrace)) {
		return ErrExpired
	}
	e.State = EscrowAwarded
	e.Winner = winner
	return nil
}

// Pay marks an awarded escrow as paid. The caller must have checked the
// winner's commitment reveal first.
func (e *Escrow) Pay() error {
	if e.State != EscrowAwarded {
		return ErrNotAwarded
	}
	e.State = EscrowPaid
	return nil
}

// Refund returns the escrow to the funder once the award window closed
// with no winner.
func (e *Escrow) Refund(caller address, now time.Time) error {
	if caller != e.Funder {
		return ErrNotFunder
	}
	if e.State != EscrowOpen {
		return ErrNotOpen
	}
	if !now.After(e.Deadline.Add(AwardGrace)) {
		return ErrNotExpired
	}
	e.State = EscrowRefunded
	return nil
}
