package doorlist

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"strings"
	"testing"
	"time"

	"gno.land/p/g1gly3c9dw3wsua4lh23eyth0xdtfpstzdmfk949/doorcode"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	host  = testutils.TestAddress("host")
	cohst = testutils.TestAddress("cohost")
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
	dave  = testutils.TestAddress("dave")
	erin  = testutils.TestAddress("erin")

	t0    = time.Date(2026, 12, 9, 12, 0, 0, 0, time.UTC) // "now" at the start of each test
	start = "2026-12-16T18:30:00+01:00"                   // 17:30 UTC, a week later
	seed  = []byte("door-seed-16byte")
)

const realmAddrPath = "gno.land/r/g1gly3c9dw3wsua4lh23eyth0xdtfpstzdmfk949/doorlist"

func reset() {
	events = avl.Tree{}
	byEnd = avl.Tree{}
	badges = avl.Tree{}
	holdings = avl.Tree{}
	lastID = 0
	at(t0)
}

// Context setters (testing.SetRealm, SetOriginSend) act on the frame that
// calls them, so tests call them inline; only the clock and the bank are
// set from helpers.

// at moves the clock. Set the caller again afterwards.
func at(tm time.Time) {
	ctx := testing.GetContext()
	ctx.Time = tm
	testing.SetContext(ctx)
}

func user(a address) runtime.Realm { return testing.NewUserRealm(a) }

func ugnot(n int64) chain.Coins { return chain.Coins{{"ugnot", n}} }

// fund gives the realm the coins a -send would have moved to it.
func fund(n int64) {
	testing.IssueCoins(chain.PackageAddress(realmAddrPath), ugnot(n))
}

func balance(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, "ugnot")
}

func eventStart() time.Time {
	tm, _ := time.Parse(time.RFC3339, start)
	return tm
}

const (
	evTitle = "Gnomes & Ale: Prague meetup"
	evVenue = "U Fleku, Prague"
	evDesc  = "Talks about realms, then ale."
)

func TestCreateEventValidation(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "start must look like 2026-12-16T18:30:00+01:00", func(cur realm) {
		CreateEvent(cur, "x", "", "16/12/2026 18:30", 60, 10, 0, "")
	})
	uassert.AbortsWithMessage(t, cur, "start must be in the future", func(cur realm) {
		CreateEvent(cur, "x", "", "2026-12-01T18:30:00Z", 60, 10, 0, "")
	})
	uassert.AbortsWithMessage(t, cur, "capacity must be 1 to 5000", func(cur realm) {
		CreateEvent(cur, "x", "", start, 60, 0, 0, "")
	})
	uassert.AbortsWithMessage(t, cur, "an event needs a title", func(cur realm) {
		CreateEvent(cur, "   ", "", start, 60, 10, 0, "")
	})
	uassert.AbortsWithMessage(t, cur, "duration must be 1 minute to 14 days", func(cur realm) {
		CreateEvent(cur, "x", "", start, 0, 10, 0, "")
	})
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	id := CreateEvent(cross(cur), evTitle, evVenue, start, 150, 10, 0, evDesc)
	uassert.Equal(t, 1, id)
	e := getEvent(id)
	uassert.True(t, e.Start.Equal(eventStart()))
	uassert.True(t, e.End.Equal(eventStart().Add(150*time.Minute)))
	uassert.Equal(t, host, e.Owner)
}

func TestFreeTicketsWaitlistAndReturn(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	id := CreateEvent(cross(cur), evTitle, evVenue, start, 150, 2, 0, evDesc)

	testing.SetRealm(user(alice))
	testing.SetOriginSend(nil)
	uassert.Equal(t, int(Active), int(GetTicket(cross(cur), id)))
	uassert.AbortsWithMessage(t, cur, "you already have a ticket for this event", func(cur realm) { GetTicket(cur, id) })
	testing.SetRealm(user(bob))
	testing.SetOriginSend(nil)
	uassert.Equal(t, int(Active), int(GetTicket(cross(cur), id)))
	testing.SetRealm(user(carol))
	testing.SetOriginSend(nil)
	uassert.Equal(t, int(Waitlisted), int(GetTicket(cross(cur), id)))
	testing.SetRealm(user(dave))
	testing.SetOriginSend(nil)
	uassert.Equal(t, int(Waitlisted), int(GetTicket(cross(cur), id)))

	c, seats, wait, _ := Stats(id)
	uassert.Equal(t, 2, c)
	uassert.Equal(t, 2, seats)
	uassert.Equal(t, 2, wait)

	// coins on a free event are refused
	testing.SetRealm(user(erin))
	testing.SetOriginSend(ugnot(5))
	fund(5)
	uassert.AbortsWithMessage(t, cur, "this event is free: do not attach coins", func(cur realm) { GetTicket(cur, id) })

	// alice gives her seat back: carol, first in line, gets it
	testing.SetRealm(user(alice))
	testing.SetOriginSend(nil)
	ReturnTicket(cross(cur), id)
	uassert.False(t, HasTicket(id, alice))
	uassert.True(t, HasTicket(id, carol))
	_, seats, wait, _ = Stats(id)
	uassert.Equal(t, 2, seats)
	uassert.Equal(t, 1, wait)

	// alice comes back and lands on the waitlist behind dave, keeping her number
	testing.SetRealm(user(alice))
	testing.SetOriginSend(nil)
	uassert.Equal(t, int(Waitlisted), int(GetTicket(cross(cur), id)))
	uassert.Equal(t, 1, getEvent(id).ticket(alice).Number)
	uassert.Equal(t, 2, waitPosition(getEvent(id), alice))

	// after the start nobody can take or return tickets; the waitlist gets refunds
	at(eventStart().Add(time.Minute))
	testing.SetRealm(user(bob))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "the event has started", func(cur realm) { ReturnTicket(cur, id) })
	testing.SetRealm(user(dave))
	testing.SetOriginSend(nil)
	uassert.Equal(t, int64(0), ClaimRefund(cross(cur), id))
	uassert.Equal(t, int(Refunded), int(getEvent(id).ticket(dave).Status))
}

func TestPaidTicketsRefundsAndWithdraw(cur realm, t *testing.T) {
	reset()
	const price = 2_500_000 // 2.5 GNOT
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	id := CreateEvent(cross(cur), evTitle, evVenue, start, 150, 1, price, evDesc)

	testing.SetRealm(user(alice))
	testing.SetOriginSend(ugnot(price - 1))
	fund(price - 1)
	uassert.AbortsWithMessage(t, cur, "attach exactly 2500000ugnot", func(cur realm) { GetTicket(cur, id) })
	testing.SetRealm(user(alice))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "attach exactly 2500000ugnot", func(cur realm) { GetTicket(cur, id) })

	testing.SetRealm(user(alice))
	testing.SetOriginSend(ugnot(price))
	fund(price)
	uassert.Equal(t, int(Active), int(GetTicket(cross(cur), id)))
	testing.SetRealm(user(bob))
	testing.SetOriginSend(ugnot(price))
	fund(price)
	uassert.Equal(t, int(Waitlisted), int(GetTicket(cross(cur), id)))

	// alice returns her ticket: full refund, bob moves up
	before := balance(alice)
	testing.SetRealm(user(alice))
	testing.SetOriginSend(nil)
	ReturnTicket(cross(cur), id)
	uassert.Equal(t, before+price, balance(alice))
	uassert.True(t, HasTicket(id, bob))

	// the owner cannot take bob's money before he comes or the event ends
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "nothing to withdraw", func(cur realm) { Withdraw(cur, id) })
	testing.SetRealm(user(bob))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "only the event owner can do this", func(cur realm) { Withdraw(cur, id) })

	// after the end, a no-show's ticket is the owner's
	at(getEvent(id).End)
	before = balance(host)
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	uassert.Equal(t, int64(price), Withdraw(cross(cur), id))
	uassert.Equal(t, before+price, balance(host))
	uassert.AbortsWithMessage(t, cur, "nothing to withdraw", func(cur realm) { Withdraw(cur, id) })
}

func TestCancelAndClaimRefund(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	id := CreateEvent(cross(cur), evTitle, evVenue, start, 150, 1, 1_000_000, evDesc)
	testing.SetRealm(user(alice))
	testing.SetOriginSend(ugnot(1_000_000))
	fund(1_000_000)
	GetTicket(cross(cur), id)
	testing.SetRealm(user(bob))
	testing.SetOriginSend(ugnot(1_000_000))
	fund(1_000_000)
	GetTicket(cross(cur), id)

	testing.SetRealm(user(alice))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "only the event owner can do this", func(cur realm) { CancelEvent(cur, id, "") })
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	CancelEvent(cross(cur), id, "The pub flooded.")
	uassert.AbortsWithMessage(t, cur, "already cancelled", func(cur realm) { CancelEvent(cur, id, "") })

	for _, g := range []address{alice, bob} {
		before := balance(g)
		testing.SetRealm(user(g))
		testing.SetOriginSend(nil)
		uassert.Equal(t, int64(1_000_000), ClaimRefund(cross(cur), id))
		uassert.Equal(t, before+1_000_000, balance(g))
		uassert.AbortsWithMessage(t, cur, "nothing to refund", func(cur realm) { ClaimRefund(cur, id) })
	}
	testing.SetRealm(user(carol))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "the event was cancelled", func(cur realm) { GetTicket(cur, id) })
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "nothing to withdraw", func(cur realm) { Withdraw(cur, id) })
}

func TestDoorCheckIn(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	id := CreateEvent(cross(cur), evTitle, evVenue, start, 150, 10, 1_000_000, evDesc)
	testing.SetRealm(user(alice))
	testing.SetOriginSend(ugnot(1_000_000))
	fund(1_000_000)
	GetTicket(cross(cur), id)
	testing.SetRealm(user(bob))
	testing.SetOriginSend(ugnot(1_000_000))
	fund(1_000_000)
	GetTicket(cross(cur), id)

	opens := eventStart().Add(-15 * time.Minute)
	anchor := doorcode.Anchor(seed, 240)
	code := func(slot int) string { return doorcode.CodeAt(seed, 240, slot) }
	minute := func(slot int, sec int) time.Time {
		return opens.Add(time.Duration(slot)*time.Minute + time.Duration(sec)*time.Second)
	}

	testing.SetRealm(user(alice))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "the door is not open", func(cur realm) { CheckIn(cur, id, code(0)) })
	uassert.AbortsWithMessage(t, cur, "only a host can do this", func(cur realm) {
		OpenDoor(cur, id, anchor, opens.Unix(), 60, 240)
	})
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "the door can open at most 3 hours before the start", func(cur realm) {
		OpenDoor(cur, id, anchor, eventStart().Add(-4*time.Hour).Unix(), 60, 240)
	})
	OpenDoor(cross(cur), id, anchor, opens.Unix(), 60, 240)
	gotAnchor, gotOpens, gotCloses, gotSlot := DoorWindow(id)
	uassert.Equal(t, anchor, gotAnchor)
	uassert.Equal(t, opens.Unix(), gotOpens)
	uassert.Equal(t, opens.Add(4*time.Hour).Unix(), gotCloses)
	uassert.Equal(t, int64(60), gotSlot)

	at(minute(0, -30))
	testing.SetRealm(user(alice))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "doorcode: the door is not open yet", func(cur realm) { CheckIn(cur, id, code(0)) })

	at(minute(3, 10))
	testing.SetRealm(user(alice))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "doorcode: wrong or expired door code", func(cur realm) { CheckIn(cur, id, code(1)) })
	uassert.AbortsWithMessage(t, cur, "doorcode: wrong or expired door code", func(cur realm) { CheckIn(cur, id, code(5)) })
	uassert.Equal(t, 1, CheckIn(cross(cur), id, strings.ToUpper(code(3))))
	uassert.AbortsWithMessage(t, cur, "you are already in", func(cur realm) { CheckIn(cur, id, code(3)) })

	// no ticket, no entry, even with the right code
	testing.SetRealm(user(carol))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "you need a ticket for this event", func(cur realm) { CheckIn(cur, id, code(3)) })

	// bob scans a moment before the minute turns; his transaction lands after
	at(minute(4, 3))
	testing.SetRealm(user(bob))
	testing.SetOriginSend(nil)
	uassert.Equal(t, 2, CheckIn(cross(cur), id, code(3)))

	uassert.True(t, HasAttended(id, alice))
	uassert.True(t, HasAttended(id, bob))
	uassert.False(t, HasAttended(id, carol))
	uassert.Equal(t, 1, AttendanceCount(alice))
	uassert.Equal(t, 1, len(EventsAttended(bob)))

	// the owner is paid only once the event is over
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "nothing to withdraw", func(cur realm) { Withdraw(cur, id) })
	uassert.AbortsWithMessage(t, cur, "guests are already inside", func(cur realm) { CancelEvent(cur, id, "") })
	uassert.AbortsWithMessage(t, cur, "already admitted", func(cur realm) { Admit(cur, id, alice) })

	// the door closes after its window
	at(minute(240, 0))
	testing.SetRealm(user(carol))
	testing.SetOriginSend(ugnot(1_000_000))
	fund(1_000_000)
	uassert.AbortsWithMessage(t, cur, "the event has started", func(cur realm) { GetTicket(cur, id) })

	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	uassert.Equal(t, int64(2_000_000), Withdraw(cross(cur), id))
}

func TestCoHostsAndAdmitByHand(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	id := CreateEvent(cross(cur), evTitle, evVenue, start, 150, 5, 0, evDesc)
	testing.SetRealm(user(alice))
	testing.SetOriginSend(nil)
	GetTicket(cross(cur), id)

	testing.SetRealm(user(cohst))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "only a host can do this", func(cur realm) { Admit(cur, id, alice) })
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	AddCoHost(cross(cur), id, cohst)
	uassert.AbortsWithMessage(t, cur, "already a host", func(cur realm) { AddCoHost(cur, id, cohst) })
	uassert.True(t, IsHost(id, cohst))

	testing.SetRealm(user(cohst))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "hosts can admit by hand from 30 minutes before the start", func(cur realm) { Admit(cur, id, alice) })
	AddSpeaker(cross(cur), id, "Ada", "Writing realms that other realms import", alice)
	uassert.AbortsWithMessage(t, cur, "only the event owner can do this", func(cur realm) { CancelEvent(cur, id, "") })

	at(eventStart().Add(-20 * time.Minute))
	testing.SetRealm(user(cohst))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "no ticket for this guest", func(cur realm) { Admit(cur, id, bob) })
	uassert.AbortsWithMessage(t, cur, "hosts cannot admit themselves", func(cur realm) { Admit(cur, id, cohst) })
	Admit(cross(cur), id, alice)
	uassert.True(t, HasAttended(id, alice))
	uassert.Equal(t, cohst.String(), AdmittedBy(id, alice))
	uassert.True(t, strings.Contains(Render("event/1"), "1 checked in (1 by hand)"))

	// trust is per host: alice attended one event owned by host, none by bob
	uassert.Equal(t, 1, AttendedHostedBy(alice, host))
	uassert.Equal(t, 0, AttendedHostedBy(alice, bob))
	uassert.Equal(t, host, EventOwner(id))

	// a host can take an admission back; the badge goes with it
	Revoke(cross(cur), id, alice)
	uassert.False(t, HasAttended(id, alice))
	uassert.Equal(t, 0, AttendanceCount(alice))
	uassert.Equal(t, int(Active), int(getEvent(id).ticket(alice).Status))
	uassert.AbortsWithMessage(t, cur, "this guest is not admitted", func(cur realm) { Revoke(cur, id, alice) })
	Admit(cross(cur), id, alice)
	uassert.Equal(t, 1, AttendanceCount(alice))

	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	RemoveCoHost(cross(cur), id, cohst)
	uassert.False(t, IsHost(id, cohst))
}

// A code realm, or a `maketx run` script, can attach coins to the
// transaction and keep them before calling GetTicket. Paid tickets must
// refuse such callers, since OriginSend no longer means the realm was paid.
func TestPaidTicketRefusesIntermediaries(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	id := CreateEvent(cross(cur), evTitle, evVenue, start, 150, 5, 1_000_000, evDesc)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/g1gly3c9dw3wsua4lh23eyth0xdtfpstzdmfk949/middleman"))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1_000_000}})
	uassert.AbortsWithMessage(t, cur, "paid tickets need a direct call (gnokey maketx call or a wallet)", func(cur realm) {
		GetTicket(cur, id)
	})
}

func TestRenderPages(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	id := CreateEvent(cross(cur), "Hack *night* [click](javascript:alert(1))", "Lab <b>2</b>", start, 120, 3, 1_500_000,
		"Bring a laptop.\n\n# Not a heading")
	testing.SetRealm(user(alice))
	testing.SetOriginSend(ugnot(1_500_000))
	fund(1_500_000)
	GetTicket(cross(cur), id)

	home := Render("")
	uassert.True(t, strings.Contains(home, "## Coming up"), home)
	uassert.True(t, strings.Contains(home, "1.5\u00a0GNOT"))
	uassert.False(t, strings.Contains(home, "](javascript:"), "title must be sanitized")

	// a pipe in a title must not add table cells
	testing.SetRealm(user(bob))
	testing.SetOriginSend(nil)
	CreateEvent(cross(cur), "Party | x | 99 of 99 left | free", "", start, 60, 5, 5_000_000, "")
	home = Render("")
	uassert.True(t, strings.Contains(home, "Party \\| x"), home)
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)

	page := Render("event/1")
	uassert.True(t, strings.Contains(page, "Wednesday 16 December 2026, 18:30–20:30 (UTC+01:00)"), page)
	uassert.True(t, strings.Contains(page, "doorlist$help&func=GetTicket&.send=1500000ugnot&eventID=1"), page)
	uassert.True(t, strings.Contains(page, "**Seats** 1 of 3 taken"))
	uassert.True(t, strings.Contains(page, "door.html?"))
	uassert.False(t, strings.Contains(page, "<b>"), "venue must be sanitized")

	poster := Render("event/1/poster")
	uassert.True(t, strings.Contains(poster, "](data:image/svg+xml;base64,PHN2Zy"), "poster needs the QR code")

	guests := Render("event/1/guests")
	uassert.True(t, strings.Contains(guests, "| 1 | ["), guests)

	upage := Render("u/" + alice.String())
	uassert.True(t, strings.Contains(upage, "No badges yet"), upage)
	uassert.True(t, strings.Contains(upage, "| ticket |"), upage)

	// a badge appears after check-in
	at(eventStart().Add(-20 * time.Minute))
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	Admit(cross(cur), id, alice)
	upage = Render("u/" + alice.String())
	uassert.True(t, strings.Contains(upage, "## Badges (1)"), upage)
	uassert.True(t, strings.Contains(upage, "badge](data:image/svg+xml;base64,PHN2Zy"), upage)

	uassert.True(t, strings.Contains(Render("event/9"), "There is no event 9."))
	uassert.True(t, strings.Contains(Render("event/x"), "not an event number"))
	uassert.True(t, strings.Contains(Render("u/nope"), "Put your address"))
	uassert.True(t, strings.Contains(Render("host"), "$help&func=CreateEvent"))
}

func TestHelpers(t *testing.T) {
	uassert.Equal(t, "free", priceText(0))
	uassert.Equal(t, "1\u00a0GNOT", priceText(1_000_000))
	uassert.Equal(t, "0.000001\u00a0GNOT", priceText(1))
	uassert.Equal(t, "12.05\u00a0GNOT", priceText(12_050_000))
	uassert.Equal(t, "GAP", initials("Gnomes & Ale: Prague meetup"))
	uassert.Equal(t, "*", initials("!!!"))
	uassert.Equal(t, "a b", clean("  a \n b ", 10))
	uassert.Equal(t, "çç", clean("ççç", 5)) // never cuts a rune in half
	uassert.Equal(t, "0000000042", key(42))
}
