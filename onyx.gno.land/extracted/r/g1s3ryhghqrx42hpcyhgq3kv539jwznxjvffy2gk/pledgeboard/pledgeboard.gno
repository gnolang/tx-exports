// Package pledgeboard is a public commitment board on Gno.land.
//
// Anyone can post a pledge (a public commitment with a target date),
// and only the pledge's owner can later mark it fulfilled. The board
// renders as a public page on gnoweb: promises are visible to everyone,
// which is the point — a commitment nobody can see is easy to abandon.
package pledgeboard

import (
	"strconv"
	"strings"
)

// Commitment is one public commitment.
type Commitment struct {
	ID     int
	Owner  address
	Text   string
	Target string // free-form target date label, e.g. "2026-12-31"
	Done   bool
}

var (
	pledges []*Commitment
	done    int
)

// Pledge posts a new commitment for the caller and returns its ID.
func Pledge(cur realm, text string, target string) int {
	return addPledge(cur.Previous().Address(), text, target)
}

func addPledge(owner address, text string, target string) int {
	text = strings.TrimSpace(text)
	if text == "" {
		panic("pledge text must not be empty")
	}
	if len(text) > 280 {
		panic("pledge text too long (max 280 chars)")
	}
	p := &Commitment{
		ID:     len(pledges),
		Owner:  owner,
		Text:   text,
		Target: strings.TrimSpace(target),
	}
	pledges = append(pledges, p)
	return p.ID
}

// Fulfill marks one of the caller's own pledges as fulfilled.
func Fulfill(cur realm, id int) {
	fulfillAs(cur.Previous().Address(), id)
}

func fulfillAs(caller address, id int) {
	p := find(id)
	if p.Owner != caller {
		panic("only the pledge owner can fulfill it")
	}
	if p.Done {
		panic("pledge already fulfilled")
	}
	p.Done = true
	done++
}

// Count returns how many pledges exist in total.
func Count() int {
	return len(pledges)
}

// DoneCount returns how many pledges have been fulfilled.
func DoneCount() int {
	return done
}

func find(id int) *Commitment {
	if id < 0 || id >= len(pledges) {
		panic("no pledge with that id")
	}
	return pledges[id]
}

// Render draws the public board (the realm's gnoweb home page),
// or a single pledge when called with its id as the path.
func Render(path string) string {
	if path != "" {
		id, err := strconv.Atoi(path)
		if err != nil || id < 0 || id >= len(pledges) {
			return "# PledgeBoard\n\nNo pledge with that id."
		}
		return renderPledge(pledges[id])
	}

	var b strings.Builder
	b.WriteString("# PledgeBoard\n\n")
	b.WriteString("Public commitments, kept in public. Post a pledge, then come back and mark it done.\n\n")
	b.WriteString("**Pledges:** " + strconv.Itoa(len(pledges)) +
		" · **Fulfilled:** " + strconv.Itoa(done) + "\n\n")
	if len(pledges) == 0 {
		b.WriteString("No pledges yet. Be the first.\n")
		return b.String()
	}
	b.WriteString("## Latest pledges\n\n")
	start := len(pledges) - 10
	if start < 0 {
		start = 0
	}
	for i := len(pledges) - 1; i >= start; i-- {
		p := pledges[i]
		status := "open"
		if p.Done {
			status = "fulfilled"
		}
		b.WriteString("- [#" + strconv.Itoa(p.ID) + "](" + strconv.Itoa(p.ID) + ") " +
			p.Text + " — " + string(p.Owner) + " · target " + p.Target + " · " + status + "\n")
	}
	return b.String()
}

func renderPledge(p *Commitment) string {
	status := "open"
	if p.Done {
		status = "fulfilled"
	}
	return "# Pledge #" + strconv.Itoa(p.ID) + "\n\n" +
		"**" + p.Text + "**\n\n" +
		"- Owner: " + string(p.Owner) + "\n" +
		"- Target: " + p.Target + "\n" +
		"- Status: " + status + "\n"
}
