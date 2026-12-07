package rsvp

import (
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

// Addresses taken from the official Gno docs and examples.
var (
	owner = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	alice = address("g1ecely4gjy0yl6s9kt409ll330q9hk2lj9ls3ec")
	bob   = address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	carol = address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")
)

func reset() {
	events = nil
}

func TestCreateAndRender(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreateEvent(cross(cur), "Gno meetup", "Pizza and demos.", 2)
	uassert.Equal(t, 1, id)
	uassert.Equal(t, 1, EventCount())
	uassert.True(t, strings.Contains(Render(""), "0 of 2 places taken"), "list shows places")
	uassert.True(t, strings.Contains(Render("1"), "Pizza and demos."), "detail shows details")
	uassert.True(t, strings.Contains(Render("9"), "not found"), "unknown id renders a message")
	j := EventJSON(1)
	uassert.True(t, strings.Contains(j, `"capacity":2`), "json capacity")
	uassert.True(t, strings.Contains(j, `"spotsLeft":2`), "json spots")
	uassert.True(t, strings.Contains(j, `"status":"open"`), "json status")
}

func TestCreateValidation(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsWithMessage(t, cur, errTitle, func() { CreateEvent(cross(cur), "  ", "d", 5) })
	uassert.AbortsWithMessage(t, cur, errTitle, func() { CreateEvent(cross(cur), "bad\ntitle", "d", 5) })
	uassert.AbortsWithMessage(t, cur, errDetails, func() { CreateEvent(cross(cur), "ok", strings.Repeat("x", 401), 5) })
	uassert.AbortsWithMessage(t, cur, errCapacity, func() { CreateEvent(cross(cur), "ok", "d", 0) })
	uassert.AbortsWithMessage(t, cur, errCapacity, func() { CreateEvent(cross(cur), "ok", "d", 1001) })
	uassert.Equal(t, 0, EventCount())
}

func TestSignUpAndCancel(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreateEvent(cross(cur), "Small room", "", 2)

	testing.SetRealm(testing.NewUserRealm(alice))
	RSVP(cross(cur), id)
	uassert.AbortsWithMessage(t, cur, errGoing, func() { RSVP(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(bob))
	RSVP(cross(cur), id)
	uassert.True(t, strings.Contains(EventJSON(id), `"status":"full"`), "full once capacity is reached")

	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsWithMessage(t, cur, errFull, func() { RSVP(cross(cur), id) })
	uassert.AbortsWithMessage(t, cur, errNotGoing, func() { CancelRSVP(cross(cur), id) })

	// Alice gives her place up, carol takes it, alice can sign up again only if there is room.
	testing.SetRealm(testing.NewUserRealm(alice))
	CancelRSVP(cross(cur), id)
	uassert.Equal(t, 1, events[0].count)
	uassert.AbortsWithMessage(t, cur, errNotGoing, func() { CancelRSVP(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(carol))
	RSVP(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, errFull, func() { RSVP(cross(cur), id) })
	uassert.AbortsWithMessage(t, cur, errUnknown, func() { RSVP(cross(cur), 7) })
}

func TestClose(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreateEvent(cross(cur), "Closing", "", 5)

	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, errNotOwner, func() { CloseEvent(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(owner))
	CloseEvent(cross(cur), id)
	uassert.AbortsWithMessage(t, cur, errNotOpen, func() { CloseEvent(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, errClosed, func() { RSVP(cross(cur), id) })
	uassert.True(t, strings.Contains(EventJSON(id), `"status":"closed"`), "json shows closed")
}

func TestMarkdownIsEscaped(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(owner))
	CreateEvent(cross(cur), "[click](http://evil)", "", 5)
	uassert.False(t, strings.Contains(Render(""), "[click]("), "title cannot become a link")
}
