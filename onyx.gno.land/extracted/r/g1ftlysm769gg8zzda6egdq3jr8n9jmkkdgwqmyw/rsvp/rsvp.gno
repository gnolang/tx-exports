// Package rsvp is a tiny event sign-up. Anyone can create an event with a limited number of
// places; every account can take one place and give it up again. No funds are involved.
package rsvp

import (
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

const (
	maxTitleLen   = 80
	maxDetailsLen = 400
	maxCapacity   = 1000
	listLimit     = 20
)

// Panic messages. Kept as constants so tests and clients can match them.
const (
	errTitle    = "title must be 1-80 printable characters"
	errDetails  = "details must be at most 400 printable characters"
	errCapacity = "capacity must be between 1 and 1000"
	errUnknown  = "unknown event"
	errClosed   = "event is closed"
	errFull     = "event is full"
	errGoing    = "this account already has a place"
	errNotGoing = "this account has no place to give up"
	errNotOwner = "only the event creator can close it"
	errNotOpen  = "event is already closed"
)

// Event is one event with a fixed number of places.
type Event struct {
	id        int
	owner     address
	title     string
	details   string
	capacity  int
	count     int
	attendees avl.Tree // account address string -> bool (true while holding a place)
	closed    bool
}

// events[i] has id i+1.
var events []*Event

// CreateEvent opens an event owned by the caller and returns its id.
func CreateEvent(cur realm, title, details string, capacity int) int {
	title = strings.TrimSpace(title)
	if title == "" || len(title) > maxTitleLen || !cleanText(title) {
		panic(errTitle)
	}
	if len(details) > maxDetailsLen || !cleanText(details) {
		panic(errDetails)
	}
	if capacity < 1 || capacity > maxCapacity {
		panic(errCapacity)
	}
	id := len(events) + 1
	events = append(events, &Event{id: id, owner: cur.Previous().Address(), title: title, details: details, capacity: capacity})
	return id
}

// RSVP gives the caller a place at event id.
func RSVP(cur realm, id int) {
	e := mustGet(id)
	if e.closed {
		panic(errClosed)
	}
	key := cur.Previous().Address().String()
	if v := e.attendees.Get(key); v != nil && v.(bool) {
		panic(errGoing)
	}
	if e.count >= e.capacity {
		panic(errFull)
	}
	e.attendees.Set(key, true)
	e.count++
}

// CancelRSVP gives the caller's place back.
func CancelRSVP(cur realm, id int) {
	e := mustGet(id)
	key := cur.Previous().Address().String()
	v := e.attendees.Get(key)
	if v == nil || !v.(bool) {
		panic(errNotGoing)
	}
	e.attendees.Set(key, false)
	e.count--
}

// CloseEvent stops new sign-ups. Only the creator can close an event.
func CloseEvent(cur realm, id int) {
	e := mustGet(id)
	if cur.Previous().Address() != e.owner {
		panic(errNotOwner)
	}
	if e.closed {
		panic(errNotOpen)
	}
	e.closed = true
}

// EventCount returns how many events exist.
func EventCount() int {
	return len(events)
}

// EventJSON returns event id as a JSON object string (read-only).
func EventJSON(id int) string {
	return mustGet(id).json()
}

// ListJSON returns the newest events (at most 20) as a JSON array string.
func ListJSON() string {
	out := "["
	shown := 0
	for i := len(events) - 1; i >= 0 && shown < listLimit; i-- {
		if shown > 0 {
			out += ","
		}
		out += events[i].json()
		shown++
	}
	return out + "]"
}

// Render shows the event list at the root path and one event at "<id>".
func Render(path string) string {
	if path == "" {
		return renderList()
	}
	id, err := strconv.Atoi(path)
	if err != nil || id < 1 || id > len(events) {
		return "# Event not found\n\nUse a numeric event id, for example `:1`.\n"
	}
	return renderEvent(events[id-1])
}

// ---- internals ----------------------------------------------------------

func mustGet(id int) *Event {
	if id < 1 || id > len(events) {
		panic(errUnknown)
	}
	return events[id-1]
}

func (e *Event) status() string {
	switch {
	case e.closed:
		return "closed"
	case e.count >= e.capacity:
		return "full"
	default:
		return "open"
	}
}

func (e *Event) json() string {
	return "{" +
		`"id":` + strconv.Itoa(e.id) + "," +
		`"owner":` + jsonString(e.owner.String()) + "," +
		`"title":` + jsonString(e.title) + "," +
		`"details":` + jsonString(e.details) + "," +
		`"capacity":` + strconv.Itoa(e.capacity) + "," +
		`"going":` + strconv.Itoa(e.count) + "," +
		`"spotsLeft":` + strconv.Itoa(e.capacity-e.count) + "," +
		`"status":` + jsonString(e.status()) +
		"}"
}

func renderList() string {
	out := "# Events\n\n"
	if len(events) == 0 {
		return out + "No events yet.\n"
	}
	shown := 0
	for i := len(events) - 1; i >= 0 && shown < listLimit; i-- {
		e := events[i]
		out += "- **#" + strconv.Itoa(e.id) + "** " + escape(e.title) + " - " + e.status() + ", " + strconv.Itoa(e.count) + " of " + strconv.Itoa(e.capacity) + " places taken\n"
		shown++
	}
	return out
}

func renderEvent(e *Event) string {
	out := "# " + escape(e.title) + "\n\n"
	if e.details != "" {
		out += escape(e.details) + "\n\n"
	}
	out += "**Status:** " + e.status() + "\n\n"
	out += "- Places taken: " + strconv.Itoa(e.count) + " of " + strconv.Itoa(e.capacity) + "\n"
	out += "- Organiser: " + e.owner.String() + "\n"
	return out
}

// cleanText rejects control characters (and DEL), so values can sit safely in JSON and Markdown.
func cleanText(s string) bool {
	for i := 0; i < len(s); i++ {
		if s[i] < 0x20 || s[i] == 0x7f {
			return false
		}
	}
	return true
}

// escape stops user text from turning into Markdown formatting or links.
func escape(s string) string {
	out := ""
	for i := 0; i < len(s); i++ {
		switch s[i] {
		case '\\', '`', '*', '_', '[', ']', '<', '>', '#', '|':
			out += "\\"
		}
		out += s[i : i+1] // copy the raw byte so multi-byte UTF-8 stays intact
	}
	return out
}

// jsonString quotes s as a JSON string. Input has already passed cleanText.
func jsonString(s string) string {
	out := `"`
	for i := 0; i < len(s); i++ {
		switch s[i] {
		case '"':
			out += `\"`
		case '\\':
			out += `\\`
		default:
			out += s[i : i+1]
		}
	}
	return out + `"`
}
