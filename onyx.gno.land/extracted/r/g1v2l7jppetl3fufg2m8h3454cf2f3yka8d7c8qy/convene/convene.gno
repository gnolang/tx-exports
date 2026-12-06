// Package convene is Convene: on-chain event RSVPs with waitlists.
//
// Anyone can create an event with a fixed capacity. Guests RSVP on-chain:
// the first `capacity` guests are confirmed, everyone after that joins a
// waitlist in order. When a confirmed guest cancels, the first waitlisted
// guest is promoted automatically in the same transaction. The organizer
// checks guests in at the door. There is no backend and no coin handling:
// the realm's Render page is the public event board on gnoweb.
//
// Rules enforced by the realm (not by a frontend):
//   - one RSVP per address per event (no duplicate spots, no queue jumping)
//   - the organizer cannot RSVP to their own event
//   - only the organizer can check guests in or cancel the event
//   - a cancelled event takes no new RSVPs
//   - waitlist promotion is strictly first-in, first-out
//
// The core logic lives in plain functions that take the caller as a string,
// so it can be unit tested without a chain context. The exported crossing
// functions only read the caller from the realm context and delegate.
package convene

import (
	"strconv"
	"strings"
	"time"
)

const (
	maxEvents    = 500
	maxTitleLen  = 80
	maxCapacity  = 1000
	minCapacity  = 1
)

// Event is one gathering on the board.
type Event struct {
	ID         int
	Organizer  string
	Title      string
	StartsAt   int64 // unix seconds, as supplied at creation
	Capacity   int
	Cancelled  bool
	Confirmed  []string
	Waitlist   []string
	CheckedIn  map[string]bool
}

var events []*Event

// --- core logic (caller passed in, directly testable) ---

func cleanTitle(s string) string {
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.ReplaceAll(s, "\r", " ")
	return strings.TrimSpace(s)
}

func mustEvent(id int) *Event {
	if id < 0 || id >= len(events) {
		panic("convene: unknown event id")
	}
	return events[id]
}

func indexOf(list []string, who string) int {
	for i, v := range list {
		if v == who {
			return i
		}
	}
	return -1
}

func removeAt(list []string, i int) []string {
	return append(list[:i], list[i+1:]...)
}

func createEvent(caller, title string, startsAt, now int64, capacity int) int {
	if len(events) >= maxEvents {
		panic("convene: event board is full")
	}
	title = cleanTitle(title)
	if title == "" || len(title) > maxTitleLen {
		panic("convene: title must be 1-80 characters")
	}
	if capacity < minCapacity || capacity > maxCapacity {
		panic("convene: capacity must be between 1 and 1000")
	}
	if startsAt <= now {
		panic("convene: start time must be in the future")
	}
	e := &Event{
		ID:        len(events),
		Organizer: caller,
		Title:     title,
		StartsAt:  startsAt,
		Capacity:  capacity,
		CheckedIn: map[string]bool{},
	}
	events = append(events, e)
	return e.ID
}

func rsvp(caller string, id int) string {
	e := mustEvent(id)
	if e.Cancelled {
		panic("convene: event is cancelled")
	}
	if caller == e.Organizer {
		panic("convene: the organizer hosts, they do not RSVP")
	}
	if indexOf(e.Confirmed, caller) >= 0 || indexOf(e.Waitlist, caller) >= 0 {
		panic("convene: already on the list for this event")
	}
	if len(e.Confirmed) < e.Capacity {
		e.Confirmed = append(e.Confirmed, caller)
		return "confirmed"
	}
	e.Waitlist = append(e.Waitlist, caller)
	return "waitlisted:" + strconv.Itoa(len(e.Waitlist))
}

func cancelRSVP(caller string, id int) string {
	e := mustEvent(id)
	if i := indexOf(e.Confirmed, caller); i >= 0 {
		e.Confirmed = removeAt(e.Confirmed, i)
		delete(e.CheckedIn, caller)
		if len(e.Waitlist) > 0 {
			promoted := e.Waitlist[0]
			e.Waitlist = e.Waitlist[1:]
			e.Confirmed = append(e.Confirmed, promoted)
			return "cancelled; promoted " + promoted
		}
		return "cancelled"
	}
	if i := indexOf(e.Waitlist, caller); i >= 0 {
		e.Waitlist = removeAt(e.Waitlist, i)
		return "cancelled"
	}
	panic("convene: not on the list for this event")
}

func checkIn(caller string, id int, guest string) string {
	e := mustEvent(id)
	if caller != e.Organizer {
		panic("convene: only the organizer can check guests in")
	}
	if e.Cancelled {
		panic("convene: event is cancelled")
	}
	if indexOf(e.Confirmed, guest) < 0 {
		panic("convene: guest is not confirmed for this event")
	}
	if e.CheckedIn[guest] {
		panic("convene: guest is already checked in")
	}
	e.CheckedIn[guest] = true
	return "checked in " + guest
}

func cancelEvent(caller string, id int) string {
	e := mustEvent(id)
	if caller != e.Organizer {
		panic("convene: only the organizer can cancel the event")
	}
	if e.Cancelled {
		panic("convene: event is already cancelled")
	}
	e.Cancelled = true
	return "event cancelled"
}

func statusOf(id int, who string) string {
	e := mustEvent(id)
	if who == e.Organizer {
		return "organizer"
	}
	if e.CheckedIn[who] {
		return "checked-in"
	}
	if indexOf(e.Confirmed, who) >= 0 {
		return "confirmed"
	}
	if i := indexOf(e.Waitlist, who); i >= 0 {
		return "waitlisted:" + strconv.Itoa(i+1)
	}
	return "none"
}

// --- exported crossing functions (what gnokey calls) ---

// CreateEvent opens a new event and returns its id.
func CreateEvent(cur realm, title string, startsAt int64, capacity int) int {
	return createEvent(cur.Previous().Address().String(), title, startsAt, time.Now().Unix(), capacity)
}

// RSVP signs the caller up: "confirmed", or "waitlisted:N" when full.
func RSVP(cur realm, id int) string {
	return rsvp(cur.Previous().Address().String(), id)
}

// CancelRSVP removes the caller; a freed confirmed spot promotes the
// first waitlisted guest in the same call.
func CancelRSVP(cur realm, id int) string {
	return cancelRSVP(cur.Previous().Address().String(), id)
}

// CheckIn marks a confirmed guest as arrived. Organizer only.
func CheckIn(cur realm, id int, guest address) string {
	return checkIn(cur.Previous().Address().String(), id, guest.String())
}

// CancelEvent cancels the whole event. Organizer only.
func CancelEvent(cur realm, id int) string {
	return cancelEvent(cur.Previous().Address().String(), id)
}

// --- read-only getters ---

// EventCount returns how many events were ever created.
func EventCount() int { return len(events) }

// GetEvent returns the public fields of one event.
func GetEvent(id int) (title, organizer string, startsAt int64, capacity, confirmed, waitlisted, checkedIn int, cancelled, found bool) {
	if id < 0 || id >= len(events) {
		return "", "", 0, 0, 0, 0, 0, false, false
	}
	e := events[id]
	return e.Title, e.Organizer, e.StartsAt, e.Capacity, len(e.Confirmed), len(e.Waitlist), len(e.CheckedIn), e.Cancelled, true
}

// Status reports who someone is for an event:
// organizer / checked-in / confirmed / waitlisted:N / none.
func Status(id int, who address) string {
	return statusOf(id, who.String())
}

// --- Render (the gnoweb board) ---

func shortAddr(a string) string {
	if len(a) > 16 {
		return a[:8] + "..." + a[len(a)-4:]
	}
	return a
}

func renderIndex() string {
	var b strings.Builder
	b.WriteString("# Convene\n\n")
	b.WriteString("On-chain event RSVPs with waitlists. Create an event, share the link, " +
		"and the realm keeps the guest list: confirmed spots, a fair first-in-first-out " +
		"waitlist, automatic promotion when someone cancels, and organizer check-in at the door. " +
		"No backend, no coins, nothing to trust but the code below.\n\n")
	if len(events) == 0 {
		b.WriteString("No events yet. Create the first one with `CreateEvent`.\n")
		return b.String()
	}
	b.WriteString("## Events\n\n")
	for _, e := range events {
		line := "- **" + e.Title + "** (id " + strconv.Itoa(e.ID) + ")" +
			" — starts at unix " + strconv.FormatInt(e.StartsAt, 10) +
			" · " + strconv.Itoa(len(e.Confirmed)) + "/" + strconv.Itoa(e.Capacity) + " confirmed" +
			" · " + strconv.Itoa(len(e.Waitlist)) + " waitlisted" +
			" · by " + shortAddr(e.Organizer)
		if e.Cancelled {
			line += " · **CANCELLED**"
		}
		b.WriteString(line + "\n")
	}
	b.WriteString("\nOpen an event page with the path set to its id, e.g. `0`.\n")
	return b.String()
}

func renderEvent(id int) string {
	e := mustEvent(id)
	var b strings.Builder
	b.WriteString("# " + e.Title + "\n\n")
	b.WriteString("- Organizer: `" + e.Organizer + "`\n")
	b.WriteString("- Starts at unix: " + strconv.FormatInt(e.StartsAt, 10) + "\n")
	b.WriteString("- Capacity: " + strconv.Itoa(e.Capacity) + "\n")
	if e.Cancelled {
		b.WriteString("- Status: **CANCELLED**\n")
	}
	b.WriteString("\n## Confirmed (" + strconv.Itoa(len(e.Confirmed)) + ")\n\n")
	if len(e.Confirmed) == 0 {
		b.WriteString("Nobody yet.\n")
	}
	for _, g := range e.Confirmed {
		mark := ""
		if e.CheckedIn[g] {
			mark = " — checked in"
		}
		b.WriteString("- `" + g + "`" + mark + "\n")
	}
	b.WriteString("\n## Waitlist (" + strconv.Itoa(len(e.Waitlist)) + ")\n\n")
	if len(e.Waitlist) == 0 {
		b.WriteString("Empty.\n")
	}
	for i, g := range e.Waitlist {
		b.WriteString(strconv.Itoa(i+1) + ". `" + g + "`\n")
	}
	return b.String()
}

// Render draws the board: "" is the index, "<id>" is one event.
func Render(path string) string {
	if path == "" {
		return renderIndex()
	}
	id, err := strconv.Atoi(strings.TrimPrefix(path, "e/"))
	if err != nil || id < 0 || id >= len(events) {
		return "# Convene\n\nNo such event. See the board for the full list.\n"
	}
	return renderEvent(id)
}
