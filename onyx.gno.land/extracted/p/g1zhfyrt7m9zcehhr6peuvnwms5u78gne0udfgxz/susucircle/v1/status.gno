package susucircle

import "errors"

// Status is where a circle is in its life.
//
//	Open ──(last seat filled)──▶ Active ──(final payout)──▶ Completed
//	  │                            │  │
//	  │                            │  └──(deadline missed, round resolved)──▶ Defaulted
//	  └──────(organiser cancels before any payout)─────▶ Cancelled
type Status int

const (
	StatusOpen      Status = iota // gathering members
	StatusActive                  // rounds are running
	StatusCompleted               // every member has collected once
	StatusCancelled               // closed early, all held coins refunded
	StatusDefaulted               // a round missed its deadline; open round refunded
)

func (s Status) String() string {
	switch s {
	case StatusOpen:
		return "open"
	case StatusActive:
		return "active"
	case StatusCompleted:
		return "completed"
	case StatusCancelled:
		return "cancelled"
	case StatusDefaulted:
		return "defaulted"
	}
	return "unknown"
}

// Emoji gives each status a small badge for the markdown UI.
func (s Status) Emoji() string {
	switch s {
	case StatusOpen:
		return "🟢"
	case StatusActive:
		return "🔄"
	case StatusCompleted:
		return "🏁"
	case StatusCancelled:
		return "⛔"
	case StatusDefaulted:
		return "⏰"
	}
	return "❔"
}

// Event is something that can happen to a circle.
type Event int

const (
	EventJoin    Event = iota // a member takes a free seat
	EventLeave                // a member gives up their seat before the start
	EventFill                 // the last seat is taken
	EventDeposit              // a member pays into the current round
	EventPayout               // a funded round pays its recipient
	EventFinish               // the final round has paid out
	EventCancel               // the organiser closes the circle
	EventResolve              // an overdue round is closed out (see deadline.gno)
)

var (
	ErrNotOpen      = errors.New("susucircle: the circle is no longer taking members")
	ErrNotActive    = errors.New("susucircle: the circle is not running rounds")
	ErrCannotCancel = errors.New("susucircle: a circle can only be cancelled before its first payout")
	ErrBadEvent     = errors.New("susucircle: unknown event")
)

// Next is the circle's whole state machine in one table. It returns the
// status after ev happens in status s, or an error when the event is not
// allowed there. paidOut says whether any round has already paid a member;
// once someone has collected, cancelling would let them walk away with
// everyone else's money, so it is refused.
func Next(s Status, ev Event, paidOut bool) (Status, error) {
	switch ev {
	case EventJoin, EventLeave:
		if s != StatusOpen {
			return s, ErrNotOpen
		}
		return StatusOpen, nil
	case EventFill:
		if s != StatusOpen {
			return s, ErrNotOpen
		}
		return StatusActive, nil
	case EventDeposit, EventPayout:
		if s != StatusActive {
			return s, ErrNotActive
		}
		return StatusActive, nil
	case EventFinish:
		if s != StatusActive {
			return s, ErrNotActive
		}
		return StatusCompleted, nil
	case EventCancel:
		if s == StatusOpen || (s == StatusActive && !paidOut) {
			return StatusCancelled, nil
		}
		return s, ErrCannotCancel
	case EventResolve:
		// Whether the round is really overdue and unfunded is checked by
		// CanResolve; here we only say which status it may happen in.
		if s != StatusActive {
			return s, ErrNotActive
		}
		return StatusDefaulted, nil
	}
	return s, ErrBadEvent
}
