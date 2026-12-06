package convene

import "testing"

const (
	host  = "g1host000000000000000000000000000000000"
	alice = "g1alice00000000000000000000000000000000"
	bob   = "g1bob0000000000000000000000000000000000"
	carol = "g1carol000000000000000000000000000000000"
	now0  = int64(1_800_000_000)
)

func reset() { events = nil }

func panics(fn func()) (did bool) {
	defer func() { did = recover() != nil }()
	fn()
	return false
}

func TestCreateEventValidation(t *testing.T) {
	reset()
	if id := createEvent(host, "  Launch Night  ", now0+3600, now0, 2); id != 0 {
		t.Fatalf("first event id = %d, want 0", id)
	}
	if events[0].Title != "Launch Night" {
		t.Fatalf("title not trimmed: %q", events[0].Title)
	}
	if !panics(func() { createEvent(host, "", now0+3600, now0, 2) }) {
		t.Fatal("empty title accepted")
	}
	if !panics(func() { createEvent(host, "x", now0-1, now0, 2) }) {
		t.Fatal("past start time accepted")
	}
	if !panics(func() { createEvent(host, "x", now0+3600, now0, 0) }) {
		t.Fatal("capacity 0 accepted")
	}
	if !panics(func() { createEvent(host, "x", now0+3600, now0, 1001) }) {
		t.Fatal("capacity 1001 accepted")
	}
}

func TestRSVPAndWaitlist(t *testing.T) {
	reset()
	id := createEvent(host, "Meetup", now0+3600, now0, 2)
	if got := rsvp(alice, id); got != "confirmed" {
		t.Fatalf("alice rsvp = %q", got)
	}
	if got := rsvp(bob, id); got != "confirmed" {
		t.Fatalf("bob rsvp = %q", got)
	}
	if got := rsvp(carol, id); got != "waitlisted:1" {
		t.Fatalf("carol rsvp = %q, want waitlisted:1", got)
	}
	if !panics(func() { rsvp(alice, id) }) {
		t.Fatal("duplicate rsvp accepted")
	}
	if !panics(func() { rsvp(host, id) }) {
		t.Fatal("organizer rsvp accepted")
	}
	if s := statusOf(id, carol); s != "waitlisted:1" {
		t.Fatalf("carol status = %q", s)
	}
}

func TestWaitlistPromotionOnCancel(t *testing.T) {
	reset()
	id := createEvent(host, "Meetup", now0+3600, now0, 1)
	rsvp(alice, id)
	rsvp(bob, id) // waitlisted
	got := cancelRSVP(alice, id)
	if got != "cancelled; promoted "+bob {
		t.Fatalf("cancel result = %q", got)
	}
	if s := statusOf(id, bob); s != "confirmed" {
		t.Fatalf("bob status after promotion = %q", s)
	}
	if s := statusOf(id, alice); s != "none" {
		t.Fatalf("alice status after cancel = %q", s)
	}
	// bob cancels too; nobody left to promote
	if got := cancelRSVP(bob, id); got != "cancelled" {
		t.Fatalf("bob cancel = %q", got)
	}
	if !panics(func() { cancelRSVP(carol, id) }) {
		t.Fatal("cancel by non-guest accepted")
	}
}

func TestCheckInRules(t *testing.T) {
	reset()
	id := createEvent(host, "Meetup", now0+3600, now0, 2)
	rsvp(alice, id)
	if !panics(func() { checkIn(alice, id, alice) }) {
		t.Fatal("non-organizer check-in accepted")
	}
	if !panics(func() { checkIn(host, id, bob) }) {
		t.Fatal("check-in of non-confirmed guest accepted")
	}
	if got := checkIn(host, id, alice); got != "checked in "+alice {
		t.Fatalf("check-in = %q", got)
	}
	if s := statusOf(id, alice); s != "checked-in" {
		t.Fatalf("alice status = %q", s)
	}
	if !panics(func() { checkIn(host, id, alice) }) {
		t.Fatal("double check-in accepted")
	}
}

func TestCancelEvent(t *testing.T) {
	reset()
	id := createEvent(host, "Meetup", now0+3600, now0, 2)
	if !panics(func() { cancelEvent(alice, id) }) {
		t.Fatal("non-organizer cancel accepted")
	}
	cancelEvent(host, id)
	if !panics(func() { rsvp(alice, id) }) {
		t.Fatal("rsvp to cancelled event accepted")
	}
	if !panics(func() { cancelEvent(host, id) }) {
		t.Fatal("double cancel accepted")
	}
}

func TestRender(t *testing.T) {
	reset()
	id := createEvent(host, "Demo Day", now0+3600, now0, 1)
	rsvp(alice, id)
	rsvp(bob, id)
	idx := Render("")
	if idx == "" || events[0].Title != "Demo Day" {
		t.Fatal("index render broken")
	}
	page := Render("0")
	if page == "" {
		t.Fatal("event render empty")
	}
	if got := Render("99"); got == "" {
		t.Fatal("unknown event render empty")
	}
	_, _, _, _, conf, wait, _, _, found := GetEvent(id)
	if !found || conf != 1 || wait != 1 {
		t.Fatalf("GetEvent counts conf=%d wait=%d found=%v", conf, wait, found)
	}
}
