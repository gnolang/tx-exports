package numberstand

import (
	"time"
)

// The rule layer: every function here takes the acting address and returns a
// plain error-free value or panics with a message a user can read. The crossing
// functions in api.gno only check that a user called them, read the address and
// delegate, so the rules can be tested without a realm frame.

func openStand(owner address, name string, now time.Time) int {
	name = cleanName2(name, MaxNameLen)
	if name == "" {
		panic("stand name is required")
	}
	if len(stands) >= MaxStands {
		panic("too many stands on this realm")
	}
	s := &Stand{ID: len(stands) + 1, Owner: owner, Name: name, OpenedAt: now}
	stands = append(stands, s)
	return s.ID
}

func take(s *Stand, who address, displayName string, now time.Time) int {
	if position(s, who) != 0 {
		panic("you already hold a ticket here")
	}
	if len(s.Queue) >= MaxQueue {
		panic("this queue is full")
	}
	s.Next++
	s.Queue = append(s.Queue, Ticket{
		Number:  s.Next,
		Holder:  who,
		Name:    cleanName(displayName),
		TakenAt: now,
	})
	return s.Next
}

func callNext(s *Stand, who address, now time.Time) int {
	if s.Owner != who {
		panic("only the counter can do that")
	}
	if len(s.Queue) == 0 {
		panic("the queue is empty")
	}
	if s.Serving != 0 {
		panic("serve or skip the called ticket first")
	}
	s.Queue[0].Called = true
	s.Queue[0].CalledAt = now
	s.Serving = s.Queue[0].Number
	return s.Serving
}

func serve(s *Stand, who address) {
	if s.Owner != who {
		panic("only the counter can do that")
	}
	if s.Serving == 0 {
		panic("no ticket is being called")
	}
	s.Queue = s.Queue[1:]
	s.Served++
	s.Serving = 0
}

func skip(s *Stand, who address) {
	if s.Owner != who {
		panic("only the counter can do that")
	}
	if s.Serving == 0 {
		panic("no ticket is being called")
	}
	s.Queue = s.Queue[1:]
	s.Skipped++
	s.Serving = 0
}

func cancel(s *Stand, who address) {
	for i, t := range s.Queue {
		if t.Holder != who {
			continue
		}
		if t.Called {
			panic("your number has been called; the counter has to serve or skip it")
		}
		s.Queue = append(s.Queue[:i], s.Queue[i+1:]...)
		return
	}
	panic("you have no ticket here")
}

func closeStand(s *Stand, who address) {
	if s.Owner != who {
		panic("only the counter can do that")
	}
	if len(s.Queue) != 0 {
		panic("the queue is not empty")
	}
	s.Closed = true
}
