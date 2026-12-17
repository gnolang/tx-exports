package rsvp

import (
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nym-croft001/croftkit/v1"
)

func resetEvents() {
	events = avl.Tree{}
	totalRSVPs = 0
	uniqueAttendees = avl.Tree{}
}

func assertAborts(t *testing.T, label string, fn func()) {
	t.Helper()
	if r := revive(fn); r == nil {
		t.Errorf("%s: expected abort/panic, got none", label)
	}
}

// TestRSVPCapacityCancelAndCheckInT15 covers E3 security threat T15:
// capacity cap enforced, duplicate RSVP rejected, attendee Cancel frees seat
// (deposit-fair), and only owner can CheckIn.
func TestRSVPCapacityCancelAndCheckInT15(cur realm, t *testing.T) {
	resetEvents()
	owner := testutils.TestAddress("rsvp-owner")
	alice := testutils.TestAddress("rsvp-alice")
	bob := testutils.TestAddress("rsvp-bob")
	carol := testutils.TestAddress("rsvp-carol")

	// Owner configures 2-seat event.
	testing.SetRealm(testing.NewUserRealm(owner))
	Configure(cross(cur), "meetup", "Gno Lagos #1", 2)

	// Alice and Bob join; duplicate join panics.
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), owner, "meetup", "Bringing demos!")
	assertAborts(t, "duplicate Join", func() {
		Join(cross(cur), owner, "meetup", "Again")
	})

	testing.SetRealm(testing.NewUserRealm(bob))
	Join(cross(cur), owner, "meetup", `<gno-button href="/r/x$help" />`)

	// T15: 3rd attendee Carol rejected because event is at full capacity (2/2).
	testing.SetRealm(testing.NewUserRealm(carol))
	assertAborts(t, "T15 over-capacity Join", func() {
		Join(cross(cur), owner, "meetup", "Waitlist me")
	})

	// T15: Non-owner cannot CheckIn.
	testing.SetRealm(testing.NewUserRealm(alice))
	assertAborts(t, "T15 non-owner CheckIn", func() {
		CheckIn(cross(cur), "meetup", alice)
	})

	// Owner checks in Alice.
	testing.SetRealm(testing.NewUserRealm(owner))
	CheckIn(cross(cur), "meetup", alice)
	if !IsCheckedIn(owner, "meetup", alice) {
		t.Fatalf("expected alice to be checked in")
	}

	// Render shows 2/2 seats, check-in badge, and neutralized note.
	out := Widget().Render(croftkit.RenderCtx{Owner: owner, PageID: "meetup"})
	if !strings.Contains(out, "2 / 2 seats") || !strings.Contains(out, "(checked in)") || strings.Contains(out, "/r/x$help") {
		t.Fatalf("rsvp render unexpected:\n%s", out)
	}

	// Bob cancels -> seat frees up and Carol can now join!
	testing.SetRealm(testing.NewUserRealm(bob))
	Cancel(cross(cur), owner, "meetup")
	if AttendeeCount(owner, "meetup") != 1 {
		t.Fatalf("expected 1 attendee after Cancel, got %d", AttendeeCount(owner, "meetup"))
	}

	testing.SetRealm(testing.NewUserRealm(carol))
	Join(cross(cur), owner, "meetup", "Got the freed seat!")
	if AttendeeCount(owner, "meetup") != 2 {
		t.Fatalf("expected 2 attendees after Carol joined, got %d", AttendeeCount(owner, "meetup"))
	}
}
