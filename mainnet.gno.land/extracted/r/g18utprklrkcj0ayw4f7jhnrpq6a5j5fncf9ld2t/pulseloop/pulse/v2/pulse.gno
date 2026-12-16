// Package pulse adds two things to PulseLoop.
//
// Anyone can vouch for a realm that is in the loop, with a short note. The
// owner of a member realm can check in, to show that it is still alive.
// Every action is a direct call from a user account.
//
// Version 2: an owner can check in once per UTC calendar day, instead of once
// every 20 hours as in v1. Everything else is the same as v1.
//
// A vouch costs its sender gas and storage, and each address can give a limited
// number of them, but any wallet can vouch, so a vouch is a community signal and
// not proof of trust.
package pulse

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/markdown/sanitize/v0"

	"gno.land/r/g18utprklrkcj0ayw4f7jhnrpq6a5j5fncf9ld2t/pulseloop/ring/v1"
)

const (
	realmPrefix = "gno.land/r/"

	maxNote       = 80
	pageSize      = 50
	topShown      = 20
	aliveSeconds  = 30 * 24 * 60 * 60
	secondsPerDay = 24 * 60 * 60
)

// Limits that keep one wallet, or one member, from filling the realm.
var (
	maxVouchesPerMember = 300
	maxVouchesGiven     = 25
)

type vouch struct {
	voter address
	note  string
	at    int64
}

type checkin struct {
	count int
	last  int64
}

var (
	// vouches holds the vouches for each realm path, oldest first.
	vouches = map[string][]vouch{}
	// given counts the vouches each address has given.
	given = map[address]int{}
	// checkins holds the check-ins of each realm path.
	checkins = map[string]checkin{}
)

// Vouch says that the realm at path is worth visiting. The path must be in the
// loop. Vouching again replaces your note. You cannot vouch for your own realm.
func Vouch(cur realm, path, note string) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("call Vouch directly from your account")
	}
	voter := prev.Address()
	if !ring.Has(path) {
		panic("this realm is not in the loop")
	}
	if strings.HasPrefix(path, realmPrefix+voter.String()+"/") {
		panic("you cannot vouch for your own realm")
	}
	note = checkNote(note)
	now := time.Now().Unix()

	list := vouches[path]
	for i := range list {
		if list[i].voter == voter {
			list[i].note = note
			list[i].at = now
			vouches[path] = list
			return
		}
	}
	if len(list) >= maxVouchesPerMember {
		panic("this realm has the most vouches it can hold")
	}
	if given[voter] >= maxVouchesGiven {
		panic("you have given the most vouches an address can give: " + strconv.Itoa(maxVouchesGiven))
	}
	vouches[path] = append(list, vouch{voter: voter, note: note, at: now})
	given[voter]++
}

// Unvouch takes back your vouch for the realm at path.
func Unvouch(cur realm, path string) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("call Unvouch directly from your account")
	}
	voter := prev.Address()
	list := vouches[path]
	for i := range list {
		if list[i].voter == voter {
			vouches[path] = append(list[:i], list[i+1:]...)
			given[voter]--
			return
		}
	}
	panic("you have not vouched for this realm")
}

// CheckIn shows that your realm is alive. Only the address that owns the realm's
// path can check in, and the realm must be in the loop. It can be done once per UTC
// calendar day: a check-in on a new UTC day is allowed even a few minutes after one on the day before.
func CheckIn(cur realm, path string) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("call CheckIn directly from your account")
	}
	if !strings.HasPrefix(path, realmPrefix+prev.Address().String()+"/") {
		panic("you can only check in a realm under your own address")
	}
	if !ring.Has(path) {
		panic("this realm is not in the loop")
	}
	now := time.Now().Unix()
	c := checkins[path]
	if c.count > 0 && now/secondsPerDay == c.last/secondsPerDay {
		panic("already checked in today (UTC)")
	}
	c.count++
	c.last = now
	checkins[path] = c
}

// VouchCount returns how many addresses have vouched for path.
func VouchCount(path string) int {
	return len(vouches[path])
}

// VouchList returns up to limit vouches for path, oldest first, starting at
// offset, for programs to read. Each line is: address, tab, note, tab, unix time.
func VouchList(path string, offset, limit int) string {
	list := vouches[path]
	if offset < 0 {
		offset = 0
	}
	if limit < 1 || limit > pageSize {
		limit = pageSize
	}
	var out strings.Builder
	for i := offset; i < len(list) && i < offset+limit; i++ {
		v := list[i]
		out.WriteString(v.voter.String() + "\t" + v.note + "\t" + strconv.FormatInt(v.at, 10) + "\n")
	}
	return out.String()
}

// LastCheckIn returns "unix time, tab, number of check-ins" for path, or an
// empty string if it never checked in.
func LastCheckIn(path string) string {
	c, ok := checkins[path]
	if !ok {
		return ""
	}
	return strconv.FormatInt(c.last, 10) + "\t" + strconv.Itoa(c.count)
}

// Alive reports whether path checked in during the last 30 days.
func Alive(path string) bool {
	c, ok := checkins[path]
	return ok && time.Now().Unix()-c.last <= aliveSeconds
}

// Render shows the members with the most vouches. With a member's path it shows
// that member's vouches.
func Render(path string) string {
	if path != "" {
		return renderMember(path)
	}
	var out strings.Builder
	out.WriteString("# PulseLoop pulse\n\nVouch for realms in the loop and show that yours is alive.\n\n")
	list := ranked()
	if len(list) == 0 {
		out.WriteString("No members yet.\n")
		return out.String()
	}
	for i, e := range list {
		if i >= topShown {
			break
		}
		out.WriteString("- " + link(e.path, e.title) + ": " + count(e.n))
		if e.alive {
			out.WriteString(" (alive)")
		}
		out.WriteString("\n")
	}
	out.WriteString("\nVouch from your own account with Vouch(path, note). Members check in with CheckIn(path), once per UTC day.\n")
	return out.String()
}

func renderMember(path string) string {
	if !ring.Has(path) {
		return "# Not in the loop\n\nThis realm is not a member."
	}
	var out strings.Builder
	out.WriteString("# " + sanitize.InlineText(path) + "\n\n" + count(len(vouches[path])))
	if Alive(path) {
		out.WriteString(" (alive)")
	}
	out.WriteString("\n\n")
	list := vouches[path]
	for i := 0; i < len(list) && i < pageSize; i++ {
		out.WriteString("- " + list[i].voter.String())
		if list[i].note != "" {
			out.WriteString(": " + sanitize.InlineText(list[i].note))
		}
		out.WriteString("\n")
	}
	return out.String()
}

type entry struct {
	path  string
	title string
	n     int
	alive bool
}

// ranked returns the members of the loop, most vouched first.
func ranked() []entry {
	var out []entry
	for offset := 0; offset < 4*pageSize; offset += pageSize {
		page := ring.List(offset, pageSize)
		if page == "" {
			break
		}
		for _, line := range strings.Split(strings.TrimSpace(page), "\n") {
			parts := strings.Split(line, "\t")
			if len(parts) < 2 {
				continue
			}
			out = append(out, entry{path: parts[0], title: parts[1], n: len(vouches[parts[0]]), alive: Alive(parts[0])})
		}
	}
	for i := 1; i < len(out); i++ {
		for j := i; j > 0 && out[j].n > out[j-1].n; j-- {
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	return out
}

func count(n int) string {
	if n == 1 {
		return "1 vouch"
	}
	return strconv.Itoa(n) + " vouches"
}

func link(path, title string) string {
	return "[" + sanitize.InlineText(title) + "](" + strings.TrimPrefix(path, "gno.land") + ")"
}

func checkNote(note string) string {
	note = strings.TrimSpace(note)
	if len(note) > maxNote {
		panic("note must be at most " + strconv.Itoa(maxNote) + " bytes")
	}
	for _, c := range note {
		if c < ' ' || c == 0x7f {
			panic("note must not contain control characters")
		}
	}
	return note
}
