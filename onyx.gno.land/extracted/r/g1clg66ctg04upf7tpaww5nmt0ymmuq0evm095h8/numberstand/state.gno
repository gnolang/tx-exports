// Package numberstand is an on-chain take-a-number queue: the kind of ticket a
// barber, a clinic or a food stall hands out, kept by a realm instead of a paper
// roll. A customer takes a number, the counter calls the next one, and the order
// is fixed by the chain rather than by who is loudest. Every ticket, call, skip
// and cancellation is part of the record, so a customer can check that the queue
// moved and a shop can show that it did.
package numberstand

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

	// MaxNameLen / MaxDisplayLen keep user text on a single markdown line.
	MaxNameLen    = 48
	MaxDisplayLen = 24
)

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

// Stand is one queue. Owner is the only address allowed to call, serve and
// skip; anyone may open a stand, take a number or cancel their own ticket.
type Stand struct {
	ID       int
	Owner    address
	Name     string
	Next     int
	Serving  int
	Served   int
	Skipped  int
	OpenedAt time.Time
	Closed   bool
	Queue    []Ticket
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
