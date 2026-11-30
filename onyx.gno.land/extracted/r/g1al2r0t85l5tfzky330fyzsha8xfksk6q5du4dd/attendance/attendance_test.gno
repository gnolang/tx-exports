package attendance

import (
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	organizer = testutils.TestAddress("organizer")
	alice     = testutils.TestAddress("alice")
	bob       = testutils.TestAddress("bob")
	carol     = testutils.TestAddress("carol")
)

func reset() {
	events = avl.NewTree()
	nextID = 0
}

func expectPanic(cur realm, t *testing.T, substr string, fn func()) {
	uassert.AbortsContains(t, cur, substr, fn)
}

func TestCreateAndCheckIn(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(organizer))
	id := CreateEvent(cross(cur), "Gnome Meetup", 2, "secret-code")
	if id != 1 {
		t.Fatalf("expected event id 1, got %d", id)
	}
	ev := getEvent(id)
	if ev.Organizer != organizer {
		t.Fatalf("organizer mismatch: %s", ev.Organizer)
	}
	if ev.CodeHash == "secret-code" || ev.CodeHash == "" {
		t.Fatalf("code must be stored only as a hash")
	}

	testing.SetRealm(testing.NewUserRealm(alice))
	if got := CheckIn(cross(cur), id, "secret-code"); got != "checked-in" {
		t.Fatalf("expected checked-in, got %q", got)
	}
	if ev.Roster.Size() != 1 {
		t.Fatalf("expected roster size 1, got %d", ev.Roster.Size())
	}
}

func TestDuplicateCheckInRejected(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(organizer))
	id := CreateEvent(cross(cur), "Dup Night", 5, "pw")
	testing.SetRealm(testing.NewUserRealm(alice))
	CheckIn(cross(cur), id, "pw")
	expectPanic(cur, t, "already checked in", func() {
		CheckIn(cross(cur), id, "pw")
	})
}

func TestWrongCodeRejected(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(organizer))
	id := CreateEvent(cross(cur), "Code Night", 5, "right")
	testing.SetRealm(testing.NewUserRealm(alice))
	expectPanic(cur, t, "wrong check-in code", func() {
		CheckIn(cross(cur), id, "wrong")
	})
}

func TestCapacityWaitlist(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(organizer))
	id := CreateEvent(cross(cur), "Tiny Venue", 1, "pw")
	testing.SetRealm(testing.NewUserRealm(alice))
	if got := CheckIn(cross(cur), id, "pw"); got != "checked-in" {
		t.Fatalf("alice: expected checked-in, got %q", got)
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	if got := CheckIn(cross(cur), id, "pw"); got != "waitlisted" {
		t.Fatalf("bob: expected waitlisted, got %q", got)
	}
	ev := getEvent(id)
	if ev.Roster.Size() != 1 || ev.Waitlist.Size() != 1 {
		t.Fatalf("expected roster 1 / waitlist 1, got %d / %d", ev.Roster.Size(), ev.Waitlist.Size())
	}
	// Duplicate waitlist join is rejected too.
	expectPanic(cur, t, "already on waitlist", func() {
		CheckIn(cross(cur), id, "pw")
	})
}

func TestCloseEvent(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(organizer))
	id := CreateEvent(cross(cur), "Closing Time", 5, "pw")

	// Non-organizer cannot close.
	testing.SetRealm(testing.NewUserRealm(alice))
	expectPanic(cur, t, "only the organizer", func() {
		CloseEvent(cross(cur), id)
	})

	// Organizer closes; further check-ins are rejected.
	testing.SetRealm(testing.NewUserRealm(organizer))
	CloseEvent(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(carol))
	expectPanic(cur, t, "event is closed", func() {
		CheckIn(cross(cur), id, "pw")
	})
}

func TestRender(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(organizer))
	id := CreateEvent(cross(cur), "Render Fest", 2, "pw")
	testing.SetRealm(testing.NewUserRealm(alice))
	CheckIn(cross(cur), id, "pw")

	list := Render("")
	if !strings.Contains(list, "Render Fest") || !strings.Contains(list, "1/2 checked in") {
		t.Fatalf("list render missing event summary:\n%s", list)
	}
	page := Render("event/1")
	if !strings.Contains(page, alice.String()) || !strings.Contains(page, "Checked in: 1 / 2") {
		t.Fatalf("event render missing roster:\n%s", page)
	}
}
