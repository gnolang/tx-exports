package susucircle

import "testing"

func TestNext(t *testing.T) {
	tests := []struct {
		name    string
		from    Status
		ev      Event
		paidOut bool
		want    Status
		err     error
	}{
		// filling up
		{"join open", StatusOpen, EventJoin, false, StatusOpen, nil},
		{"leave open", StatusOpen, EventLeave, false, StatusOpen, nil},
		{"fill open", StatusOpen, EventFill, false, StatusActive, nil},
		{"join active", StatusActive, EventJoin, false, StatusActive, ErrNotOpen},
		{"leave active", StatusActive, EventLeave, false, StatusActive, ErrNotOpen},
		{"join completed", StatusCompleted, EventJoin, true, StatusCompleted, ErrNotOpen},
		{"join cancelled", StatusCancelled, EventJoin, false, StatusCancelled, ErrNotOpen},
		{"fill twice", StatusActive, EventFill, false, StatusActive, ErrNotOpen},

		// money moves only while active
		{"deposit active", StatusActive, EventDeposit, true, StatusActive, nil},
		{"deposit open", StatusOpen, EventDeposit, false, StatusOpen, ErrNotActive},
		{"deposit completed", StatusCompleted, EventDeposit, true, StatusCompleted, ErrNotActive},
		{"deposit cancelled", StatusCancelled, EventDeposit, false, StatusCancelled, ErrNotActive},
		{"payout active", StatusActive, EventPayout, false, StatusActive, nil},
		{"payout open", StatusOpen, EventPayout, false, StatusOpen, ErrNotActive},
		{"finish active", StatusActive, EventFinish, true, StatusCompleted, nil},
		{"finish open", StatusOpen, EventFinish, false, StatusOpen, ErrNotActive},

		// cancelling
		{"cancel open", StatusOpen, EventCancel, false, StatusCancelled, nil},
		{"cancel before first payout", StatusActive, EventCancel, false, StatusCancelled, nil},
		{"cancel after a payout", StatusActive, EventCancel, true, StatusActive, ErrCannotCancel},
		{"cancel completed", StatusCompleted, EventCancel, true, StatusCompleted, ErrCannotCancel},
		{"cancel twice", StatusCancelled, EventCancel, false, StatusCancelled, ErrCannotCancel},

		// resolving a missed deadline
		{"resolve active", StatusActive, EventResolve, true, StatusDefaulted, nil},
		{"resolve before any payout", StatusActive, EventResolve, false, StatusDefaulted, nil},
		{"resolve open", StatusOpen, EventResolve, false, StatusOpen, ErrNotActive},
		{"resolve completed", StatusCompleted, EventResolve, true, StatusCompleted, ErrNotActive},
		{"resolve twice", StatusDefaulted, EventResolve, true, StatusDefaulted, ErrNotActive},
		{"deposit defaulted", StatusDefaulted, EventDeposit, true, StatusDefaulted, ErrNotActive},
		{"cancel defaulted", StatusDefaulted, EventCancel, false, StatusDefaulted, ErrCannotCancel},
		{"join defaulted", StatusDefaulted, EventJoin, false, StatusDefaulted, ErrNotOpen},

		{"unknown event", StatusOpen, Event(99), false, StatusOpen, ErrBadEvent},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			got, err := Next(tc.from, tc.ev, tc.paidOut)
			if got != tc.want || err != tc.err {
				t.Errorf("Next(%s, %d, %v) = (%s, %v), want (%s, %v)",
					tc.from, tc.ev, tc.paidOut, got, err, tc.want, tc.err)
			}
		})
	}
}

func TestStatusStrings(t *testing.T) {
	for s, want := range map[Status]string{
		StatusOpen: "open", StatusActive: "active", StatusCompleted: "completed",
		StatusCancelled: "cancelled", StatusDefaulted: "defaulted", Status(42): "unknown",
	} {
		if s.String() != want {
			t.Errorf("Status(%d).String() = %q, want %q", int(s), s.String(), want)
		}
		if s.Emoji() == "" {
			t.Errorf("Status(%d) has no badge", int(s))
		}
	}
}
