package numberstandv3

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
	s := &Stand{
		ID:       len(stands) + 1,
		Owner:    owner,
		Counters: []address{owner},
		Name:     name,
		OpenedAt: now,
	}
	stands = append(stands, s)
	return s.ID
}

// addCounter lets the owner put a second chair behind the counter.
func addCounter(s *Stand, who, staff address) {
	if s.Owner != who {
		panic("only the owner can change the counter list")
	}
	if s.Closed {
		panic("this stand is closed")
	}
	if isCounter(s, staff) {
		panic("that address already works this counter")
	}
	if len(s.Counters) >= MaxCounters {
		panic("too many counters on this stand")
	}
	s.Counters = append(s.Counters, staff)
}

// removeCounter takes one address off the counter list. The owner stays: a stand
// whose owner could be removed would have nobody able to close it.
func removeCounter(s *Stand, who, staff address) {
	if s.Owner != who {
		panic("only the owner can change the counter list")
	}
	if staff == s.Owner {
		panic("the owner cannot be removed from the counter")
	}
	for i, c := range s.Counters {
		if c != staff {
			continue
		}
		s.Counters = append(s.Counters[:i], s.Counters[i+1:]...)
		return
	}
	panic("that address does not work this counter")
}

func take(s *Stand, who address, displayName string, now time.Time) int {
	if s.Closed {
		panic("this stand is closed")
	}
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
	if !isCounter(s, who) {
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
	s.LastCallAt = now
	s.SilenceMark = false
	return s.Serving
}

func serve(s *Stand, who address, now time.Time) {
	if !isCounter(s, who) {
		panic("only the counter can do that")
	}
	if s.Serving == 0 {
		panic("no ticket is being called")
	}
	t := s.Queue[0]
	if !t.CalledAt.IsZero() {
		sample(s, int64(now.Sub(t.CalledAt)/time.Second))
	}
	record(s, t, "served", now)
	s.Queue = s.Queue[1:]
	s.Served++
	s.Serving = 0
}

func skip(s *Stand, who address, now time.Time) {
	if !isCounter(s, who) {
		panic("only the counter can do that")
	}
	if s.Serving == 0 {
		panic("no ticket is being called")
	}
	record(s, s.Queue[0], "no-show", now)
	s.Queue = s.Queue[1:]
	s.Skipped++
	s.Serving = 0
}

func cancel(s *Stand, who address, now time.Time) {
	for i, t := range s.Queue {
		if t.Holder != who {
			continue
		}
		if t.Called {
			panic("your number has been called; the counter has to serve or skip it")
		}
		record(s, t, "cancelled", now)
		s.Cancelled++
		s.Queue = append(s.Queue[:i], s.Queue[i+1:]...)
		return
	}
	panic("you have no ticket here")
}

// pass hands a ticket to somebody else — the friend who arrives while you are
// stuck at work — keeping its number and its place in line.
func pass(s *Stand, who, to address, now time.Time) {
	idx := -1
	for i, t := range s.Queue {
		if t.Holder == who {
			idx = i
			break
		}
	}
	if idx < 0 {
		panic("you have no ticket here")
	}
	if s.Queue[idx].Called {
		panic("your number has been called; it can no longer be handed over")
	}
	if to == who {
		panic("that is already your ticket")
	}
	if position(s, to) != 0 {
		panic("that address already holds a ticket here")
	}
	s.Queue[idx].Holder = to
	s.Passed++
}

// markStalled puts a silence on the record. Any user may do it — never the
// counter — and only when the stand has people waiting and has been quiet for
// longer than its own observed service time (never less than MinSilence). One
// mark per silence: the next call clears it.
func markStalled(s *Stand, who address, now time.Time) {
	if s.Closed {
		panic("this stand is closed")
	}
	if isCounter(s, who) {
		panic("the counter cannot mark its own stand stalled")
	}
	if len(s.Queue) == 0 {
		panic("nobody is waiting at this stand")
	}
	if quietSeconds(s, now) < silenceThreshold(s) {
		panic("this stand is still inside its observed service time")
	}
	if s.SilenceMark {
		panic("this silence is already on the record")
	}
	s.SilenceMark = true
	s.Stalls++
}

func closeStand(s *Stand, who address) {
	if s.Owner != who {
		panic("only the owner can do that")
	}
	if len(s.Queue) != 0 {
		panic("the queue is not empty")
	}
	s.Closed = true
}
