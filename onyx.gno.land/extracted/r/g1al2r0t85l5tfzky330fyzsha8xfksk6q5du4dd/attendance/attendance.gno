// Package attendance is a proof-of-attendance / event check-in realm.
//
// An organizer creates an event with a name, a capacity and a check-in
// code. Only a hash commitment of the code is stored on-chain, never the
// code itself. Attendees check in by presenting the code; each address
// can check in at most once per event. When an event is full, further
// check-ins join a waitlist. The organizer can close an event.
//
// The realm holds no coins and handles no tokens.
package attendance

import (
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

// Event is a single check-in event.
type Event struct {
	ID        int
	Name      string
	Organizer address
	Capacity  int
	CodeHash  string // hex(sha256(code)) -- the code itself is never stored
	Closed    bool
	Roster    *avl.Tree // key: attendee address string, value: int (1-based check-in order)
	Waitlist  *avl.Tree // key: attendee address string, value: int (1-based waitlist order)
}

var (
	events  = avl.NewTree() // key: zero-padded event ID, value: *Event
	nextID  int
)

// hashCode returns the on-chain commitment for a check-in code.
func hashCode(code string) string {
	sum := sha256.Sum256([]byte(code))
	return hex.EncodeToString(sum[:])
}

func eventKey(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

func getEvent(id int) *Event {
	v := events.Get(eventKey(id))
	if v == nil {
		panic("event not found")
	}
	return v.(*Event)
}

// CreateEvent creates a new event and returns its ID.
// The caller (from the realm context, never a parameter) is the organizer.
func CreateEvent(cur realm, name string, capacity int, code string) int {
	if strings.TrimSpace(name) == "" {
		panic("event name must not be empty")
	}
	if capacity <= 0 {
		panic("capacity must be positive")
	}
	if code == "" {
		panic("check-in code must not be empty")
	}
	nextID++
	ev := &Event{
		ID:        nextID,
		Name:      name,
		Organizer: cur.Previous().Address(),
		Capacity:  capacity,
		CodeHash:  hashCode(code),
		Roster:    avl.NewTree(),
		Waitlist:  avl.NewTree(),
	}
	events.Set(eventKey(ev.ID), ev)
	return ev.ID
}

// CheckIn checks the caller in to an event using its check-in code.
// Returns "checked-in" or "waitlisted".
func CheckIn(cur realm, eventID int, code string) string {
	ev := getEvent(eventID)
	if ev.Closed {
		panic("event is closed")
	}
	if hashCode(code) != ev.CodeHash {
		panic("wrong check-in code")
	}
	attendee := cur.Previous().Address().String()
	if ev.Roster.Has(attendee) {
		panic("already checked in")
	}
	if ev.Waitlist.Has(attendee) {
		panic("already on waitlist")
	}
	if ev.Roster.Size() < ev.Capacity {
		ev.Roster.Set(attendee, ev.Roster.Size()+1)
		return "checked-in"
	}
	ev.Waitlist.Set(attendee, ev.Waitlist.Size()+1)
	return "waitlisted"
}

// CloseEvent closes an event. Only its organizer can close it.
func CloseEvent(cur realm, eventID int) {
	ev := getEvent(eventID)
	if cur.Previous().Address() != ev.Organizer {
		panic("only the organizer can close this event")
	}
	ev.Closed = true
}

// Render renders the event list (path "") or one event (path "event/<id>").
func Render(path string) string {
	if path == "" {
		return renderList()
	}
	parts := strings.Split(path, "/")
	if len(parts) == 2 && parts[0] == "event" {
		id, err := strconv.Atoi(parts[1])
		if err != nil {
			return "# Attendance\n\nInvalid event id.\n"
		}
		if events.Get(eventKey(id)) == nil {
			return "# Attendance\n\nEvent not found.\n"
		}
		return renderEvent(getEvent(id))
	}
	return "# Attendance\n\nNot found. Go to the [event list]().\n"
}

func renderList() string {
	var b strings.Builder
	b.WriteString("# Proof-of-Attendance\n\n")
	b.WriteString("On-chain event check-in. Organizers create events, attendees check in with a code, and the roster below is the public, tamper-evident record.\n\n")
	if events.Size() == 0 {
		b.WriteString("No events yet.\n")
		return b.String()
	}
	b.WriteString("## Events\n\n")
	events.Iterate("", "", func(key string, value interface{}) bool {
		ev := value.(*Event)
		status := "open"
		if ev.Closed {
			status = "closed"
		}
		b.WriteString("- [#" + strconv.Itoa(ev.ID) + " " + ev.Name + "](event/" + strconv.Itoa(ev.ID) + ") — " +
			strconv.Itoa(ev.Roster.Size()) + "/" + strconv.Itoa(ev.Capacity) + " checked in, " +
			strconv.Itoa(ev.Waitlist.Size()) + " waitlisted, " + status + "\n")
		return false
	})
	return b.String()
}

func renderEvent(ev *Event) string {
	var b strings.Builder
	b.WriteString("# Event #" + strconv.Itoa(ev.ID) + ": " + ev.Name + "\n\n")
	b.WriteString("- Organizer: `" + ev.Organizer.String() + "`\n")
	status := "open"
	if ev.Closed {
		status = "closed"
	}
	b.WriteString("- Status: " + status + "\n")
	b.WriteString("- Checked in: " + strconv.Itoa(ev.Roster.Size()) + " / " + strconv.Itoa(ev.Capacity) + "\n")
	b.WriteString("- Waitlisted: " + strconv.Itoa(ev.Waitlist.Size()) + "\n\n")
	b.WriteString("## Roster\n\n")
	if ev.Roster.Size() == 0 {
		b.WriteString("No check-ins yet.\n\n")
	} else {
		ev.Roster.Iterate("", "", func(key string, value interface{}) bool {
			b.WriteString("- `" + key + "`\n")
			return false
		})
		b.WriteString("\n")
	}
	b.WriteString("## Waitlist\n\n")
	if ev.Waitlist.Size() == 0 {
		b.WriteString("Waitlist is empty.\n")
	} else {
		ev.Waitlist.Iterate("", "", func(key string, value interface{}) bool {
			b.WriteString("- `" + key + "`\n")
			return false
		})
	}
	return b.String()
}
