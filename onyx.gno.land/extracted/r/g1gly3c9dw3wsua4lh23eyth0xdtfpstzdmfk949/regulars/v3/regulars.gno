// Package regulars is the tavern wall: only people who were checked in with
// a door code at a Doorlist event run by a host the wall trusts can write on
// it. It shows how another realm uses Doorlist attendance as a permission.
//
// v3 reads Doorlist v3 (as v2 read v2) and counts door check-ins only: a host's hand
// admission is not enough.
//
// Anyone can host a Doorlist event and admit their friends, so a badge is
// worth what its host is worth. The wall counts events owned by the hosts
// on its list; the deployer starts the list and can add more.
package regulars

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/r/g1gly3c9dw3wsua4lh23eyth0xdtfpstzdmfk949/doorlist/v3"
)

// admin manages the list of trusted hosts. Deploying under another
// namespace replaces this address with the deployer's.
const admin address = "g1gly3c9dw3wsua4lh23eyth0xdtfpstzdmfk949"

const (
	maxHosts = 20
	maxNote  = 280
	maxNotes = 500 // the oldest notes fall off the wall
	showLast = 50
)

type note struct {
	author address
	text   string
	at     time.Time
	visits int // Doorlist check-ins when the note was written
}

var (
	notes   []note
	trusted = []address{admin}
)

// TrustHost adds a host whose events count.
func TrustHost(cur realm, host address) {
	if cur.Previous().Address() != admin {
		panic("admin only")
	}
	if !host.IsValid() || len(trusted) >= maxHosts {
		panic("invalid host or list full")
	}
	for _, h := range trusted {
		if h == host {
			return
		}
	}
	trusted = append(trusted, host)
}

// Visits counts the events of trusted hosts where addr was checked in with
// a door code.
func Visits(addr address) int {
	n := 0
	for _, id := range doorlist.EventsAttended(addr) {
		if !doorlist.DoorVerified(id, addr) {
			continue
		}
		owner := doorlist.EventOwner(id)
		for _, h := range trusted {
			if h == owner {
				n++
				break
			}
		}
	}
	return n
}

// Sign writes a note on the wall. It needs at least one Doorlist check-in.
func Sign(cur realm, text string) {
	author := cur.Previous().Address()
	visits := Visits(author)
	if visits == 0 {
		panic("regulars only: check in with a door code at an event of a trusted host first")
	}
	text = strings.Join(strings.Fields(text), " ")
	if text == "" || len(text) > maxNote {
		panic("a note is 1 to 280 bytes")
	}
	notes = append(notes, note{author: author, text: text, at: time.Now(), visits: visits})
	if len(notes) > maxNotes {
		notes = notes[len(notes)-maxNotes:]
	}
}

// Render shows the newest notes, with how many events each author attended.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# The regulars' wall\n\n")
	b.WriteString("Only people checked in with a door code at a [Doorlist](/r/g1gly3c9dw3wsua4lh23eyth0xdtfpstzdmfk949/doorlist/v3) event of a trusted host can write here (")
	for i, h := range trusted {
		if i > 0 {
			b.WriteString(", ")
		}
		s := h.String()
		b.WriteString(s[:8] + "…" + s[len(s)-4:])
	}
	b.WriteString("). ")
	b.WriteString("[Sign the wall](/r/g1gly3c9dw3wsua4lh23eyth0xdtfpstzdmfk949/regulars/v3$help&func=Sign)\n\n")
	if len(notes) == 0 {
		b.WriteString("*The wall is still clean.*\n")
		return b.String()
	}
	for i := len(notes) - 1; i >= 0 && i >= len(notes)-showLast; i-- {
		n := notes[i]
		s := n.author.String()
		b.WriteString("> " + sanitize.InlineText(n.text) + "\n>\n> — " + s[:8] + "…" + s[len(s)-4:] +
			" · " + strconv.Itoa(n.visits) + " event(s) · " + n.at.UTC().Format("2 Jan 2006") + "\n\n")
	}
	return b.String()
}
