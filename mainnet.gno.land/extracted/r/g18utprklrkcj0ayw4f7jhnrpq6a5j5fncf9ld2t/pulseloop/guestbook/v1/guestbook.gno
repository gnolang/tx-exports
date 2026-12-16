// Package guestbook is a public guestbook, and a member of the PulseLoop ring.
//
// Anyone with a wallet can leave a short line with Sign. The book never grows
// without limit: each address keeps its latest few lines, and the book as a
// whole keeps the latest hundred.
//
// Every signature is a direct call from a user account.
package guestbook

import (
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"

	"gno.land/r/g18utprklrkcj0ayw4f7jhnrpq6a5j5fncf9ld2t/pulseloop/ring/v1"
)

const (
	selfPath = "gno.land/r/g18utprklrkcj0ayw4f7jhnrpq6a5j5fncf9ld2t/pulseloop/guestbook/v1"
	owner    = address("g18utprklrkcj0ayw4f7jhnrpq6a5j5fncf9ld2t")

	maxMessage = 120
	shown      = 30
)

// Limits that keep one wallet from filling the book.
var (
	keepTotal = 100
	keepEach  = 5
)

type entry struct {
	id   int
	who  address
	text string
}

var (
	// entries holds the lines in the book, oldest first.
	entries []entry
	nextID  = 1
)

// init joins the loop when the realm is approved.
func init(cur realm) {
	ring.Join(cross(cur), "Guestbook")
}

// Sign leaves a line in the book. Each address keeps its latest few lines, and
// the oldest line in the book is dropped when it is full.
func Sign(cur realm, message string) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("call Sign directly from your account")
	}
	who := prev.Address()
	text := checkMessage(message)

	mine, oldest := 0, -1
	for i := range entries {
		if entries[i].who == who {
			if oldest < 0 {
				oldest = i
			}
			mine++
		}
	}
	if mine >= keepEach {
		entries = removeAt(entries, oldest)
	}

	entries = append(entries, entry{id: nextID, who: who, text: text})
	nextID++

	if len(entries) > keepTotal {
		entries = append([]entry{}, entries[len(entries)-keepTotal:]...)
	}
}

// Delete removes one line, by its number. Only the owner can call it, to deal
// with spam.
func Delete(cur realm, id int) {
	if cur.Previous().Address() != owner {
		panic("only the owner can delete a line")
	}
	for i := range entries {
		if entries[i].id == id {
			entries = removeAt(entries, i)
			return
		}
	}
	panic("no line with this number")
}

// JoinLoop joins the loop again after LeaveLoop. Only the owner can call it.
func JoinLoop(cur realm) {
	if cur.Previous().Address() != owner {
		panic("only the owner can join the loop")
	}
	ring.Join(cross(cur), "Guestbook")
}

// LeaveLoop removes this realm from the loop. Only the owner can call it.
func LeaveLoop(cur realm) {
	if cur.Previous().Address() != owner {
		panic("only the owner can leave the loop")
	}
	ring.Leave(cross(cur))
}

// Count returns how many lines are in the book.
func Count() int {
	return len(entries)
}

// Render shows the latest lines, then the links to the neighbours in the loop.
// The first paragraph is plain text, because PulseLoop shows it as the description.
func Render(_ string) string {
	var out strings.Builder
	out.WriteString("# PulseLoop Guestbook\n\n")
	out.WriteString("A public wall for visitors to the loop. Anyone with a wallet can leave a short line.\n\n")
	out.WriteString("Leave a line with [Sign](" + strings.TrimPrefix(selfPath, "gno.land") + "$help&func=Sign) from your own account. ")
	out.WriteString("Each address keeps its latest " + strconv.Itoa(keepEach) + " lines.\n\n")

	if len(entries) == 0 {
		out.WriteString("No lines yet. Be the first.\n")
	} else {
		out.WriteString(strconv.Itoa(len(entries)) + " in the book:\n\n")
	}
	for i, n := len(entries)-1, 0; i >= 0 && n < shown; i, n = i-1, n+1 {
		out.WriteString("- **" + short(entries[i].who) + "**: " + sanitize.InlineText(entries[i].text) + "\n")
	}
	return out.String() + ring.Footer(selfPath)
}

func short(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:7] + "..." + s[len(s)-5:]
}

func removeAt(list []entry, i int) []entry {
	return append(list[:i], list[i+1:]...)
}

func checkMessage(message string) string {
	message = strings.TrimSpace(message)
	if message == "" || len(message) > maxMessage {
		panic("message must be 1 to " + strconv.Itoa(maxMessage) + " bytes")
	}
	for _, c := range message {
		if c < ' ' || c == 0x7f {
			panic("message must not contain control characters")
		}
	}
	return message
}
