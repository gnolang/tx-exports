// Package numberstand is an on-chain take-a-number queue: the kind of ticket a
// barber, a clinic or a food stall hands out, kept by a realm instead of a paper
// roll. A customer takes a number, the counter calls the next one, and the order
// is fixed by the chain rather than by who is loudest. Every ticket, call, skip
// and cancellation is part of the record, so a customer can check that the queue
// moved and a shop can show that it did.
//
// v0.3 adds three things a paper roll never had: the stand publishes the service
// time it actually observed (not an estimate), a number that was closed keeps a
// receipt after it leaves the queue, and anyone — not the shop — can put a
// silence on the record when a stand with people waiting stops calling.
package numberstandv3

import (
	"strings"
	"time"
)

const (
	// MaxStands bounds the list rendered on the home page.
	MaxStands = 200

	// MaxQueue bounds one stand's queue so a render and a shift stay small
	// enough for one transaction.
	MaxQueue = 60

	// MaxCounters bounds the staff list of one stand.
	MaxCounters = 8

	// MaxHistory bounds the receipts one stand keeps.
	MaxHistory = 50

	// MaxSamples bounds the service-time evidence one stand keeps.
	MaxSamples = 20

	// MaxNameLen / MaxDisplayLen keep user text on a single markdown line.
	MaxNameLen    = 48
	MaxDisplayLen = 24
)

// MinSilence is the shortest silence that can be marked as a stall, whatever the
// stand's observed service time says. A stand is never accused of stalling while
// it is still inside this window.
const MinSilence = 10 * time.Minute

// Ticket is one place in line. Number is never reused inside a stand, so a
// skipped ticket leaves a permanent gap: that gap is the evidence that somebody
// was called and did not come.
type Ticket struct {
	Number   int
	Holder   address
	Name     string
	TakenAt  time.Time
	CalledAt time.Time
	Called   bool
}

// Record is what a number leaves behind when it leaves the queue: a receipt a
// customer can point at and a shop cannot rewrite.
type Record struct {
	Number  int
	Name    string
	Outcome string // served, no-show, cancelled
	TakenAt time.Time
	EndedAt time.Time
	HeldSec int64
}

// Stand is one queue. Owner opened it and can change the counter list; every
// counter may call, serve and skip; anyone may open a stand, take a number,
// cancel their own ticket, hand it to somebody else, or mark a silence.
type Stand struct {
	ID          int
	Owner       address
	Counters    []address
	Name        string
	Next        int
	Serving     int
	Served      int
	Skipped     int
	Cancelled   int
	Passed      int
	Stalls      int
	SilenceMark bool
	OpenedAt    time.Time
	LastCallAt  time.Time
	Closed      bool
	Queue       []Ticket
	History     []Record
	Service     []int64 // seconds observed between a call and its serve
}

// stands is the whole state of the realm, indexed by ID-1.
var stands []*Stand

func getStand(id int) *Stand {
	if id < 1 || id > len(stands) {
		panic("no such stand")
	}
	return stands[id-1]
}

// position returns the 1-based place of addr in the queue, 0 when not in it.
func position(s *Stand, addr address) int {
	for i, t := range s.Queue {
		if t.Holder == addr {
			return i + 1
		}
	}
	return 0
}

// isCounter reports whether addr may act at the counter of s.
func isCounter(s *Stand, addr address) bool {
	for _, c := range s.Counters {
		if c == addr {
			return true
		}
	}
	return false
}

// observed returns the service-time evidence a stand has: how many serves it is
// based on, the average, the fastest and the slowest, all in whole seconds.
// With no serves yet every value is zero and no estimate is published.
func observed(s *Stand) (n int, avg, fastest, slowest int64) {
	n = len(s.Service)
	if n == 0 {
		return 0, 0, 0, 0
	}
	var sum int64
	fastest, slowest = s.Service[0], s.Service[0]
	for _, v := range s.Service {
		sum += v
		if v < fastest {
			fastest = v
		}
		if v > slowest {
			slowest = v
		}
	}
	return n, sum / int64(n), fastest, slowest
}

// silenceThreshold is how long a stand may stay quiet, with people waiting,
// before anyone can put that silence on the record. It is twice the observed
// service time, and never shorter than MinSilence.
func silenceThreshold(s *Stand) int64 {
	base := int64(MinSilence / time.Second)
	if n, avg, _, _ := observed(s); n > 0 && 2*avg > base {
		base = 2 * avg
	}
	return base
}

// quietSeconds is how long it has been since the stand last called anybody.
func quietSeconds(s *Stand, now time.Time) int64 {
	last := s.OpenedAt
	if s.LastCallAt.After(last) {
		last = s.LastCallAt
	}
	d := int64(now.Sub(last) / time.Second)
	if d < 0 {
		return 0
	}
	return d
}

// record appends a receipt and keeps the ring bounded.
func record(s *Stand, t Ticket, outcome string, now time.Time) {
	held := int64(now.Sub(t.TakenAt) / time.Second)
	if held < 0 {
		held = 0
	}
	s.History = append(s.History, Record{
		Number:  t.Number,
		Name:    t.Name,
		Outcome: outcome,
		TakenAt: t.TakenAt,
		EndedAt: now,
		HeldSec: held,
	})
	if len(s.History) > MaxHistory {
		s.History = s.History[len(s.History)-MaxHistory:]
	}
}

// sample appends one observed service time and keeps the ring bounded.
func sample(s *Stand, sec int64) {
	if sec < 0 {
		sec = 0
	}
	s.Service = append(s.Service, sec)
	if len(s.Service) > MaxSamples {
		s.Service = s.Service[len(s.Service)-MaxSamples:]
	}
}

// findRecord returns the receipt for one number, if the stand still has it.
func findRecord(s *Stand, number int) (Record, bool) {
	for _, r := range s.History {
		if r.Number == number {
			return r, true
		}
	}
	return Record{}, false
}

// cleanName2 collapses whitespace, drops characters that break a markdown
// table cell, and caps the length.
func cleanName2(s string, max int) string {
	out := make([]rune, 0, len(s))
	space := false
	for _, r := range s {
		if r == '|' || r == '\n' || r == '\r' {
			r = '/'
		}
		if r == ' ' || r == '\t' {
			if !space && len(out) > 0 {
				out = append(out, ' ')
			}
			space = true
			continue
		}
		space = false
		out = append(out, r)
		if len(out) >= max {
			break
		}
	}
	return strings.TrimSpace(string(out))
}

func cleanName(s string) string { return cleanName2(s, MaxDisplayLen) }
