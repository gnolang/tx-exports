package doorlist

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"strings"
	"testing"
	"time"

	"gno.land/p/g1gly3c9dw3wsua4lh23eyth0xdtfpstzdmfk949/doorcode/v2"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc721/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// Context setters (testing.SetRealm, SetOriginSend) act on the frame that
// calls them, so tests call them inline; only the clock and the bank are set
// from helpers.

const realmPath = "gno.land/r/g1gly3c9dw3wsua4lh23eyth0xdtfpstzdmfk949/doorlist/v3"

var (
	host  = testutils.TestAddress("host")
	cohst = testutils.TestAddress("cohost")
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
	dave  = testutils.TestAddress("dave")

	t0    = time.Date(2026, 12, 9, 12, 0, 0, 0, time.UTC)
	start = "2026-12-16T18:30:00+01:00" // 17:30 UTC, a week later
	seed  = []byte("door-seed-16byte")
)

const (
	evTitle = "Gnomes & Ale: Prague meetup"
	evVenue = "U Fleku, Prague"
	evDesc  = "Talks about realms, then ale."
)

var ledgers int

// reset starts from an empty realm, with a fresh ticket ledger.
func reset(cur realm) {
	ledgers++
	nft, ledger = grc721.NewToken("Doorlist tickets", "DOOR", seqid.ID(ledgers), cur)
	ledger.RegisterExtension(deskOnly{})
	events = avl.Tree{}
	byEnd = avl.Tree{}
	badges = avl.Tree{}
	holdings = avl.Tree{}
	lastID = 0
	at(t0)
}

func at(tm time.Time) {
	ctx := testing.GetContext()
	ctx.Time = tm
	testing.SetContext(ctx)
}

func user(a address) runtime.Realm { return testing.NewUserRealm(a) }

func ugnot(n int64) chain.Coins { return chain.Coins{{"ugnot", n}} }

// fund gives the realm the coins a -send would have moved to it.
func fund(n int64) { testing.IssueCoins(chain.PackageAddress(realmPath), ugnot(n)) }

func balance(a address) int64 { return banker.NewReadonlyBanker().GetCoin(a, "ugnot") }

func realmBalance() int64 { return balance(chain.PackageAddress(realmPath)) }

func eventStart() time.Time {
	tm, _ := time.Parse(time.RFC3339, start)
	return tm
}

func TestCreateEventValidation(cur realm, t *testing.T) {
	reset(cur)
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	cases := []struct {
		msg string
		f   func(cur realm)
	}{
		{"start must look like 2026-12-16T18:30:00+01:00", func(cur realm) { CreateEvent(cur, "x", "", "16/12/2026", 60, 10, 0, 1, 0, 0, "") }},
		{"start must be in the future", func(cur realm) { CreateEvent(cur, "x", "", "2026-12-01T18:30:00Z", 60, 10, 0, 1, 0, 0, "") }},
		{"duration must be 1 minute to 120 days", func(cur realm) { CreateEvent(cur, "x", "", start, 121*24*60, 10, 0, 1, 0, 0, "") }},
		{"capacity must be 1 to 5000", func(cur realm) { CreateEvent(cur, "x", "", start, 60, 0, 0, 1, 0, 0, "") }},
		{"tickets per address must be 1 to 10", func(cur realm) { CreateEvent(cur, "x", "", start, 60, 10, 0, 11, 0, 0, "") }},
		{"tickets per address must be 1 to 10", func(cur realm) { CreateEvent(cur, "x", "", start, 60, 10, 0, 0, 0, 0, "") }},
		{"resale markup must be 0 to 5000 (50%)", func(cur realm) { CreateEvent(cur, "x", "", start, 60, 10, 0, 1, 5001, 0, "") }},
		{"no-show fee must be 0 to 10000 (100%)", func(cur realm) { CreateEvent(cur, "x", "", start, 60, 10, 0, 1, 0, 10001, "") }},
		{"an event needs a title", func(cur realm) { CreateEvent(cur, "  ", "", start, 60, 10, 0, 1, 0, 0, "") }},
	}
	for _, c := range cases {
		uassert.AbortsWithMessage(t, cur, c.msg, c.f)
	}
	id := CreateEvent(cross(cur), evTitle, evVenue, start, 90*24*60, 10, 0, 2, 1000, 2000, evDesc)
	uassert.Equal(t, 1, id)
	e := getEvent(id)
	uassert.True(t, e.End.Equal(eventStart().Add(90*24*time.Hour)))
	uassert.Equal(t, host, EventOwner(id))
}

func TestTicketsAreTokensAndCapped(cur realm, t *testing.T) {
	reset(cur)
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	id := CreateEvent(cross(cur), evTitle, evVenue, start, 150, 3, 0, 2, 0, 0, evDesc)

	testing.SetRealm(user(alice))
	testing.SetOriginSend(nil)
	uassert.Equal(t, "1-1", GetTicket(cross(cur), id))
	uassert.Equal(t, "1-2", GetTicket(cross(cur), id))
	uassert.AbortsWithMessage(t, cur, "one address may hold 2 ticket(s) for this event", func(cur realm) { GetTicket(cur, id) })

	owner, err := Token().OwnerOf(grc721.TokenID("1-2"))
	uassert.NoError(t, err)
	uassert.Equal(t, alice, owner)
	n, _ := Token().BalanceOf(alice)
	uassert.Equal(t, int64(2), n)
	uassert.Equal(t, int64(2), Token().TotalSupply())

	// coins on a free event are refused
	testing.SetRealm(user(bob))
	testing.SetOriginSend(ugnot(5))
	uassert.AbortsWithMessage(t, cur, "this is free: do not attach coins", func(cur realm) { GetTicket(cur, id) })

	testing.SetRealm(user(bob))
	testing.SetOriginSend(nil)
	GetTicket(cross(cur), id) // last seat
	testing.SetRealm(user(carol))
	testing.SetOriginSend(nil)
	uassert.Equal(t, "1-4", GetTicket(cross(cur), id)) // waitlist
	_, status, _, _ := TicketStatus("1-4")
	uassert.Equal(t, "waitlist", status)

	// alice gives one seat back: carol moves up, the token is burned
	testing.SetRealm(user(alice))
	testing.SetOriginSend(nil)
	ReturnTicket(cross(cur), "1-1")
	_, status, _, _ = TicketStatus("1-4")
	uassert.Equal(t, "ticket", status)
	_, _, _, ok := TicketStatus("1-1")
	uassert.False(t, ok)
	_, err = Token().OwnerOf(grc721.TokenID("1-1"))
	uassert.Error(t, err)
	uassert.Equal(t, 1, len(TicketsOf(id, alice)))

	// only the holder can touch a ticket
	testing.SetRealm(user(bob))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "this is not your ticket", func(cur realm) { ReturnTicket(cur, "1-2") })
}

func TestLedgerRefusesEveryMoveButTheDesk(cur realm, t *testing.T) {
	reset(cur)
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	id := CreateEvent(cross(cur), evTitle, evVenue, start, 150, 3, 0, 1, 0, 0, evDesc)
	testing.SetRealm(user(alice))
	testing.SetOriginSend(nil)
	GetTicket(cross(cur), id)

	// the view refuses writes
	uassert.ErrorIs(t, Token().TransferFrom(0, cur, alice, bob, grc721.TokenID("1-1")), grc721.ErrReadonly)
	uassert.ErrorIs(t, Token().Approve(0, cur, bob, grc721.TokenID("1-1")), grc721.ErrReadonly)
	uassert.ErrorIs(t, Token().SetApprovalForAll(0, cur, bob, true), grc721.ErrReadonly)

	// and the ledger itself refuses a transfer the desk did not start
	uassert.PanicsWithMessage(t, cur, "tickets change hands only at the resale desk", func() {
		ledger.TransferFrom(alice, alice, bob, grc721.TokenID("1-1"))
	})
}

func TestResaleDesk(cur realm, t *testing.T) {
	reset(cur)
	const price = 1_000_000
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	id := CreateEvent(cross(cur), evTitle, evVenue, start, 150, 5, price, 1, 1000, 2000, evDesc) // +10% resale

	testing.SetRealm(user(alice))
	testing.SetOriginSend(ugnot(price))
	fund(price)
	GetTicket(cross(cur), id)
	testing.SetRealm(user(carol))
	testing.SetOriginSend(ugnot(price))
	fund(price)
	GetTicket(cross(cur), id)

	testing.SetRealm(user(alice))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "list at 0 to 1100000ugnot: face value plus at most 10%", func(cur realm) { List(cur, "1-1", 1_100_001) })
	List(cross(cur), "1-1", 1_100_000)

	// not in the first minute, not to the seller, not beyond a buyer's cap
	testing.SetRealm(user(bob))
	testing.SetOriginSend(ugnot(1_100_000))
	uassert.AbortsWithMessage(t, cur, "this listing opens to buyers a minute after it was posted", func(cur realm) { BuyListed(cur, "1-1") })
	at(t0.Add(61 * time.Second))
	testing.SetRealm(user(alice))
	testing.SetOriginSend(ugnot(1_100_000))
	uassert.AbortsWithMessage(t, cur, "this is your own listing", func(cur realm) { BuyListed(cur, "1-1") })
	testing.SetRealm(user(carol))
	testing.SetOriginSend(ugnot(1_100_000))
	uassert.AbortsWithMessage(t, cur, "one address may hold 1 ticket(s) for this event", func(cur realm) { BuyListed(cur, "1-1") })
	testing.SetRealm(user(bob))
	testing.SetOriginSend(ugnot(1_000_000))
	uassert.AbortsWithMessage(t, cur, "attach exactly 1100000ugnot", func(cur realm) { BuyListed(cur, "1-1") })

	escrow := InEscrow(id)
	before := balance(alice)
	testing.SetRealm(user(bob))
	testing.SetOriginSend(ugnot(1_100_000))
	fund(1_100_000)
	BuyListed(cross(cur), "1-1")
	uassert.Equal(t, before+1_100_000, balance(alice)) // the seller is paid at once
	uassert.Equal(t, escrow, InEscrow(id))             // the face value stays with the ticket
	owner, _ := Token().OwnerOf(grc721.TokenID("1-1"))
	uassert.Equal(t, bob, owner)
	uassert.True(t, HasTicket(id, bob))
	uassert.False(t, HasTicket(id, alice))

	// a code realm cannot pay for a listing on a user's behalf
	testing.SetRealm(user(carol))
	testing.SetOriginSend(nil)
	List(cross(cur), "1-2", 900_000)
	at(t0.Add(3 * time.Minute))
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/g1gly3c9dw3wsua4lh23eyth0xdtfpstzdmfk949/middleman"))
	testing.SetOriginSend(ugnot(900_000))
	uassert.AbortsWithMessage(t, cur, "paying needs a direct call (gnokey maketx call or a wallet)", func(cur realm) { BuyListed(cur, "1-2") })
	testing.SetRealm(user(carol))
	testing.SetOriginSend(nil)
	Unlist(cross(cur), "1-2")
	_, _, listed, _ := TicketStatus("1-2")
	uassert.False(t, listed)

	// resale closes at the start
	at(eventStart())
	testing.SetRealm(user(carol))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "the event has started", func(cur realm) { List(cur, "1-2", 0) })
}

func TestNoShowFeeAndWithdraw(cur realm, t *testing.T) {
	reset(cur)
	const price = 2_000_000
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	id := CreateEvent(cross(cur), evTitle, evVenue, start, 150, 5, price, 1, 0, 2500, evDesc) // 25% no-show fee
	for _, g := range []address{alice, bob, carol} {
		testing.SetRealm(user(g))
		testing.SetOriginSend(ugnot(price))
		fund(price)
		GetTicket(cross(cur), id)
	}
	uassert.Equal(t, int64(3*price), InEscrow(id))

	// alice comes in by hand; bob and carol never show up
	at(eventStart().Add(-10 * time.Minute))
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	uassert.Equal(t, "1-1", Admit(cross(cur), id, alice))
	uassert.AbortsWithMessage(t, cur, "nothing to withdraw", func(cur realm) { Withdraw(cur, id) })
	// a hand admission pays the owner in full only once the guest confirms it
	testing.SetRealm(user(alice))
	testing.SetOriginSend(nil)
	Confirm(cross(cur), "1-1")
	uassert.AbortsWithMessage(t, cur, "nothing to confirm", func(cur realm) { Confirm(cur, "1-1") })
	testing.SetRealm(user(bob))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "nothing to refund yet", func(cur realm) { Refund(cur, "1-2") })

	// after the end: bob takes back 75%; the owner gets alice's price and both fees
	at(getEvent(id).End)
	before := balance(bob)
	testing.SetRealm(user(bob))
	testing.SetOriginSend(nil)
	uassert.Equal(t, int64(1_500_000), Refund(cross(cur), "1-2"))
	uassert.Equal(t, before+1_500_000, balance(bob))

	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	uassert.Equal(t, int64(price+500_000+500_000), Withdraw(cross(cur), id))
	uassert.AbortsWithMessage(t, cur, "nothing to withdraw", func(cur realm) { Withdraw(cur, id) })

	// carol's 75% is still waiting for her, and is exactly what is left
	uassert.Equal(t, int64(1_500_000), InEscrow(id))
	testing.SetRealm(user(carol))
	testing.SetOriginSend(nil)
	uassert.Equal(t, int64(1_500_000), Refund(cross(cur), "1-3"))
	uassert.Equal(t, int64(0), InEscrow(id))
	uassert.Equal(t, int64(0), realmBalance())

	// alice keeps her badge after discarding the used ticket
	supply := Token().TotalSupply()
	testing.SetRealm(user(alice))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "nothing to refund yet", func(cur realm) { Refund(cur, "1-1") })
	Discard(cross(cur), "1-1")
	uassert.Equal(t, supply-1, Token().TotalSupply())
	uassert.True(t, HasAttended(id, alice))
	uassert.Equal(t, 1, AttendanceCount(alice))
	uassert.Equal(t, host, address(AdmittedBy(id, alice)))
	uassert.True(t, strings.Contains(Render("ticket/1-1"), "No such ticket"))
}

func TestHandAdmissionWithoutConfirmation(cur realm, t *testing.T) {
	reset(cur)
	const price = 1_000_000
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	id := CreateEvent(cross(cur), evTitle, evVenue, start, 150, 5, price, 1, 0, 3000, evDesc) // 30% fee
	for _, g := range []address{alice, bob} {
		testing.SetRealm(user(g))
		testing.SetOriginSend(ugnot(price))
		fund(price)
		GetTicket(cross(cur), id)
	}
	// a host "admits" both, with nobody at the door
	at(eventStart().Add(-20 * time.Minute))
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	Admit(cross(cur), id, alice)
	Admit(cross(cur), id, bob)
	uassert.True(t, strings.Contains(Render("ticket/1-1"), "not yet confirmed by the guest"))

	// after the end the owner gets only the fees; the guests get the rest back
	at(getEvent(id).End)
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	uassert.Equal(t, int64(600_000), Withdraw(cross(cur), id))
	testing.SetRealm(user(alice))
	testing.SetOriginSend(nil)
	uassert.Equal(t, int64(700_000), Refund(cross(cur), "1-1"))
	uassert.True(t, HasAttended(id, alice)) // the attendance stays
	// bob confirms after all: his full price goes to the owner
	testing.SetRealm(user(bob))
	testing.SetOriginSend(nil)
	Confirm(cross(cur), "1-2")
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	uassert.Equal(t, int64(700_000), Withdraw(cross(cur), id))
	uassert.Equal(t, int64(0), InEscrow(id))
	uassert.Equal(t, int64(0), realmBalance())
}

func TestReturnsDoNotUseUpTheEvent(cur realm, t *testing.T) {
	reset(cur)
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	id := CreateEvent(cross(cur), evTitle, evVenue, start, 150, 1, 0, 1, 0, 0, evDesc)
	testing.SetRealm(user(alice))
	testing.SetOriginSend(nil)
	for i := 1; i <= 40; i++ {
		tid := GetTicket(cross(cur), id)
		ReturnTicket(cross(cur), tid)
	}
	testing.SetRealm(user(bob))
	testing.SetOriginSend(nil)
	uassert.Equal(t, "1-41", GetTicket(cross(cur), id))
	_, seats, _, _ := Stats(id)
	uassert.Equal(t, 1, seats)
}

func TestLimitsAndOldListings(cur realm, t *testing.T) {
	reset(cur)
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "price out of range", func(cur realm) {
		CreateEvent(cur, "x", "", start, 60, 10, maxPrice+1, 1, 0, 0, "")
	})
	uassert.AbortsWithMessage(t, cur, "start must be within five years", func(cur realm) {
		CreateEvent(cur, "x", "", "2290-01-01T00:00:00Z", 60, 10, 0, 1, 0, 0, "")
	})
	id := CreateEvent(cross(cur), evTitle, evVenue, start, 150, 10, maxPrice, 1, 5000, 10000, evDesc)
	e := getEvent(id)
	uassert.Equal(t, int64(maxPrice), e.noShowFee())
	uassert.Equal(t, int64(maxPrice+maxPrice/2), e.ResaleCap())
	uassert.Equal(t, int64(333), bpsOf(1000, 3333))

	// a listing left open at the start no longer blocks the door
	id = CreateEvent(cross(cur), evTitle, evVenue, start, 150, 10, 0, 1, 0, 0, evDesc)
	testing.SetRealm(user(alice))
	testing.SetOriginSend(nil)
	tid := GetTicket(cross(cur), id)
	List(cross(cur), tid, 0)
	at(eventStart().Add(time.Minute))
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	Admit(cross(cur), id, alice)
	_, status, listed, _ := TicketStatus(tid)
	uassert.Equal(t, "admitted", status)
	uassert.False(t, listed)
}

func TestAgendaProposalsAndDoorOnlyFeedback(cur realm, t *testing.T) {
	reset(cur)
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	id := CreateEvent(cross(cur), evTitle, evVenue, start, 2*24*60, 50, 0, 1, 0, 0, evDesc) // two days
	uassert.AbortsWithMessage(t, cur, "a session must start during the event", func(cur realm) {
		AddSession(cur, id, "Too early", "", "", "2026-12-16T08:00:00+01:00", 30, "", "")
	})
	keynote := AddSession(cross(cur), id, "Keynote", "Ada", "Main hall", start, 45, "", "")
	workshop := AddSession(cross(cur), id, "Workshop", "Bo", "Room B", "2026-12-17T10:00:00+01:00", 90, "", "")

	// anyone proposes; a host accepts one into the programme and declines another
	testing.SetRealm(user(carol))
	testing.SetOriginSend(nil)
	p1 := ProposeSession(cross(cur), id, "Badges as permissions", "Carol", 20, "How realms read attendance.")
	p2 := ProposeSession(cross(cur), id, "Off topic", "Carol", 20, "")
	uassert.AbortsWithMessage(t, cur, "only a host can do this", func(cur realm) {
		AcceptProposal(cur, id, p1, "Room B", "2026-12-16T19:30:00+01:00")
	})
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	AcceptProposal(cross(cur), id, p1, "Room B", "2026-12-16T19:30:00+01:00")
	RejectProposal(cross(cur), id, p2, "Maybe next time")
	agendaPage := Render("event/1/agenda")
	uassert.True(t, strings.Contains(agendaPage, "### Wednesday 16 December"), agendaPage)
	uassert.True(t, strings.Contains(agendaPage, "### Thursday 17 December"), agendaPage)
	uassert.True(t, strings.Contains(agendaPage, "**Badges as permissions** | Carol |"), agendaPage)
	uassert.True(t, strings.Contains(agendaPage, "1 proposal(s) accepted"), agendaPage)

	// alice is checked in with a door code, bob only by a host's hand
	for _, g := range []address{alice, bob} {
		testing.SetRealm(user(g))
		testing.SetOriginSend(nil)
		GetTicket(cross(cur), id)
	}
	opens := eventStart().Add(-10 * time.Minute)
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	OpenDoor(cross(cur), id, doorcode.Anchor(seed, 100), opens.Unix(), 60, 100)
	at(opens.Add(2*time.Minute + 5*time.Second))
	testing.SetRealm(user(alice))
	testing.SetOriginSend(nil)
	CheckIn(cross(cur), id, doorcode.CodeAt(seed, 100, 2))
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	Admit(cross(cur), id, bob)
	uassert.True(t, DoorVerified(id, alice))
	uassert.False(t, DoorVerified(id, bob))
	poll := CreatePoll(cross(cur), id, "Next topic?", "Realms|Packages|Gas", 48)

	at(eventStart().Add(time.Hour))
	testing.SetRealm(user(bob))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "only guests checked in at the door with a door code can take part", func(cur realm) { RateSession(cur, id, keynote, 5) })
	uassert.AbortsWithMessage(t, cur, "only guests checked in at the door with a door code can take part", func(cur realm) { Vote(cur, id, poll, 1) })
	testing.SetRealm(user(carol)) // never came
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "only guests checked in at the door with a door code can take part", func(cur realm) { Vote(cur, id, poll, 1) })

	testing.SetRealm(user(alice))
	testing.SetOriginSend(nil)
	RateSession(cross(cur), id, keynote, 4)
	RateSession(cross(cur), id, keynote, 5) // replaces
	uassert.AbortsWithMessage(t, cur, "this session has not started yet", func(cur realm) { RateSession(cur, id, workshop, 5) })
	Vote(cross(cur), id, poll, 2)
	uassert.AbortsWithMessage(t, cur, "feedback: you have already voted", func(cur realm) { Vote(cur, id, poll, 1) })
	tenths, n := SessionRating(id, keynote)
	uassert.Equal(t, 50, tenths)
	uassert.Equal(t, 1, n)
	_, opts, counts := PollResult(id, poll)
	uassert.Equal(t, 3, len(opts))
	uassert.Equal(t, 1, counts[1])
	fb := Render("event/1/feedback")
	uassert.True(t, strings.Contains(fb, "5.0 ★ (1)"), fb)
	uassert.True(t, strings.Contains(fb, "checked in at the door with a door code"), fb)

	// calendar and guest list exports
	ics := EventICS(id)
	uassert.True(t, strings.HasPrefix(ics, "BEGIN:VCALENDAR\r\nVERSION:2.0\r\n"), ics)
	uassert.True(t, strings.Contains(ics, "SUMMARY:Gnomes & Ale: Prague meetup\r\n"), ics)
	uassert.True(t, strings.Contains(ics, "DTSTART:20261216T173000Z"), ics)
	uassert.True(t, strings.Contains(ics, "LOCATION:Room B\\, U Fleku\\, Prague"), ics)
	uassert.Equal(t, 4, strings.Count(ics, "BEGIN:VEVENT")) // the event and three sessions
	csv := GuestsCSV(id)
	uassert.True(t, strings.HasPrefix(csv, "ticket,holder,state,admitted_by,admitted_at_utc,confirmed\n1-1,"), csv)
	uassert.True(t, strings.Contains(csv, ",admitted,door,"), csv)
	uassert.True(t, strings.Contains(Render("event/1/calendar"), "BEGIN:VCALENDAR"))

	// a session can come off the programme
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	RemoveSession(cross(cur), id, keynote)
	uassert.False(t, strings.Contains(Render("event/1/agenda"), "Keynote"))
}

func TestCancelRefundsInFull(cur realm, t *testing.T) {
	reset(cur)
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	id := CreateEvent(cross(cur), evTitle, evVenue, start, 150, 1, 1_000_000, 1, 0, 10000, evDesc)
	testing.SetRealm(user(alice))
	testing.SetOriginSend(ugnot(1_000_000))
	fund(1_000_000)
	GetTicket(cross(cur), id)
	testing.SetRealm(user(bob))
	testing.SetOriginSend(ugnot(1_000_000))
	fund(1_000_000)
	GetTicket(cross(cur), id) // waitlist

	testing.SetRealm(user(alice))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "only the event owner can do this", func(cur realm) { CancelEvent(cur, id, "") })
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	CancelEvent(cross(cur), id, "The pub flooded.")
	for _, c := range []struct {
		g  address
		id string
	}{{alice, "1-1"}, {bob, "1-2"}} {
		before := balance(c.g)
		testing.SetRealm(user(c.g))
		testing.SetOriginSend(nil)
		uassert.Equal(t, int64(1_000_000), Refund(cross(cur), c.id))
		uassert.Equal(t, before+1_000_000, balance(c.g))
	}
	uassert.Equal(t, int64(0), InEscrow(id))
	uassert.Equal(t, int64(0), Token().TotalSupply())
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "nothing to withdraw", func(cur realm) { Withdraw(cur, id) })
}

func TestDoorCheckInSeveralTickets(cur realm, t *testing.T) {
	reset(cur)
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	id := CreateEvent(cross(cur), evTitle, evVenue, start, 150, 10, 0, 2, 0, 0, evDesc)
	testing.SetRealm(user(alice))
	testing.SetOriginSend(nil)
	GetTicket(cross(cur), id)
	GetTicket(cross(cur), id) // a +1
	List(cross(cur), "1-2", 0)

	opens := eventStart().Add(-15 * time.Minute)
	anchor := doorcode.Anchor(seed, 240)
	code := func(slot int) string { return doorcode.CodeAt(seed, 240, slot) }
	minute := func(slot int) time.Time { return opens.Add(time.Duration(slot)*time.Minute + 10*time.Second) }

	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	OpenDoor(cross(cur), id, anchor, opens.Unix(), 60, 240)
	a, o, c, s := DoorWindow(id)
	uassert.Equal(t, anchor, a)
	uassert.Equal(t, opens.Unix(), o)
	uassert.Equal(t, opens.Add(4*time.Hour).Unix(), c)
	uassert.Equal(t, int64(60), s)

	at(minute(3))
	testing.SetRealm(user(bob))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "you need a ticket for this event", func(cur realm) { CheckIn(cur, id, code(3)) })
	testing.SetRealm(user(alice))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "doorcode: wrong or expired door code", func(cur realm) { CheckIn(cur, id, code(1)) })
	uassert.Equal(t, "1-1", CheckIn(cross(cur), id, code(3)))
	// the second ticket is on the desk; once off it, the friend comes in too
	uassert.AbortsWithMessage(t, cur, "your ticket is on the resale desk: take it off first", func(cur realm) { CheckIn(cur, id, code(3)) })
	Unlist(cross(cur), "1-2")
	uassert.Equal(t, "1-2", CheckIn(cross(cur), id, strings.ToUpper(code(3))))
	uassert.AbortsWithMessage(t, cur, "you are already in", func(cur realm) { CheckIn(cur, id, code(3)) })
	_, _, _, in := Stats(id)
	uassert.Equal(t, 2, in)
	uassert.Equal(t, 1, AttendanceCount(alice))
	uassert.Equal(t, "door", AdmittedBy(id, alice))

	// a host takes one admission back; the badge stays while one remains
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	Revoke(cross(cur), "1-2")
	uassert.True(t, HasAttended(id, alice))
	Revoke(cross(cur), "1-1")
	uassert.False(t, HasAttended(id, alice))
	uassert.Equal(t, 0, AttendanceCount(alice))
	uassert.AbortsWithMessage(t, cur, "this ticket is not admitted", func(cur realm) { Revoke(cur, "1-1") })
}

func TestSalesDuringTheEvent(cur realm, t *testing.T) {
	reset(cur)
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	id := CreateEvent(cross(cur), evTitle, evVenue, start, 120, 2, 0, 1, 0, 0, evDesc)
	testing.SetRealm(user(alice))
	testing.SetOriginSend(nil)
	GetTicket(cross(cur), id)

	opens := eventStart().Add(-10 * time.Minute)
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	OpenDoor(cross(cur), id, doorcode.Anchor(seed, 240), opens.Unix(), 60, 240)

	// an hour in, a latecomer buys at the door and checks in
	at(eventStart().Add(time.Hour + 10*time.Second))
	slot := int(time.Hour/time.Minute) + 10
	testing.SetRealm(user(bob))
	testing.SetOriginSend(nil)
	uassert.Equal(t, "1-2", GetTicket(cross(cur), id))
	uassert.Equal(t, "1-2", CheckIn(cross(cur), id, doorcode.CodeAt(seed, 240, slot)))
	uassert.True(t, HasAttended(id, bob))
	page := Render("event/1")
	uassert.True(t, strings.Contains(page, "Happening now"), page)
	uassert.False(t, strings.Contains(page, "func=GetTicket"), page) // full: no link
	uassert.True(t, strings.Contains(Render("event/1/guests"), "2 seats taken"))

	// full once it has started: no waitlist
	testing.SetRealm(user(carol))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "sold out: no waitlist once the event has started", func(cur realm) { GetTicket(cur, id) })

	// after the end, nothing is on sale and the door reads closed
	at(eventStart().Add(3 * time.Hour))
	uassert.AbortsWithMessage(t, cur, "the event is over", func(cur realm) { GetTicket(cur, id) })
	page = Render("event/1")
	uassert.True(t, strings.Contains(page, "Closed: the event is over."), page)
	uassert.False(t, strings.Contains(page, "**Open** until"), page)
}

func TestSalesLinkWhileSeatsLeft(cur realm, t *testing.T) {
	reset(cur)
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	id := CreateEvent(cross(cur), evTitle, evVenue, start, 120, 5, 0, 1, 0, 0, evDesc)
	testing.SetRealm(user(alice))
	testing.SetOriginSend(nil)
	GetTicket(cross(cur), id)
	at(eventStart().Add(time.Minute))
	page := Render("event/1")
	uassert.True(t, strings.Contains(page, "func=GetTicket"), page)
	uassert.True(t, strings.Contains(page, "Happening now"), page)
	uassert.True(t, strings.Contains(Render("event/1/guests"), "1 seat taken"))
}

func TestHostsAndHandAdmission(cur realm, t *testing.T) {
	reset(cur)
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	id := CreateEvent(cross(cur), evTitle, evVenue, start, 150, 5, 0, 1, 0, 0, evDesc)
	testing.SetRealm(user(alice))
	testing.SetOriginSend(nil)
	GetTicket(cross(cur), id)

	testing.SetRealm(user(cohst))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "only a host can do this", func(cur realm) { Admit(cur, id, alice) })
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	AddCoHost(cross(cur), id, cohst)
	testing.SetRealm(user(cohst))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "hosts can admit by hand from 30 minutes before the start", func(cur realm) { Admit(cur, id, alice) })
	AddSession(cross(cur), id, "Realms that other realms import", "Ada", "", start, 30, alice, "")
	uassert.AbortsWithMessage(t, cur, "only the event owner can do this", func(cur realm) { CancelEvent(cur, id, "") })

	at(eventStart().Add(-20 * time.Minute))
	testing.SetRealm(user(cohst))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "you need a ticket for this event", func(cur realm) { Admit(cur, id, bob) })
	uassert.AbortsWithMessage(t, cur, "hosts cannot admit themselves", func(cur realm) { Admit(cur, id, cohst) })
	Admit(cross(cur), id, alice)
	uassert.Equal(t, 1, AttendedHostedBy(alice, host))
	uassert.Equal(t, 0, AttendedHostedBy(alice, bob))
	uassert.True(t, strings.Contains(Render("event/1"), "1 checked in (1 by hand)"))
}

func TestPaidTicketRefusesIntermediaries(cur realm, t *testing.T) {
	reset(cur)
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	id := CreateEvent(cross(cur), evTitle, evVenue, start, 150, 5, 1_000_000, 1, 0, 0, evDesc)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/g1gly3c9dw3wsua4lh23eyth0xdtfpstzdmfk949/middleman"))
	testing.SetOriginSend(ugnot(1_000_000))
	uassert.AbortsWithMessage(t, cur, "paying needs a direct call (gnokey maketx call or a wallet)", func(cur realm) { GetTicket(cur, id) })
}

func TestRenderPages(cur realm, t *testing.T) {
	reset(cur)
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	id := CreateEvent(cross(cur), "Hack *night* [click](javascript:alert(1))", "Lab <b>2</b>", start, 120, 3, 1_500_000, 2, 1000, 2000,
		"Bring a laptop.\n\n# Not a heading")
	testing.SetRealm(user(alice))
	testing.SetOriginSend(ugnot(1_500_000))
	fund(1_500_000)
	GetTicket(cross(cur), id)
	testing.SetOriginSend(nil)
	List(cross(cur), "1-1", 1_650_000)

	home := Render("")
	uassert.True(t, strings.Contains(home, "## Coming up"), home)
	uassert.False(t, strings.Contains(home, "](javascript:"), "title must be sanitized")

	page := Render("event/1")
	uassert.True(t, strings.Contains(page, "**Rules** up to 2 ticket(s) per address"), page)
	uassert.True(t, strings.Contains(page, "resale at most 1.65 GNOT (+10%)"), page)
	uassert.True(t, strings.Contains(page, "gets 1.2 GNOT back after the end (no-show fee 20%)"), page)
	uassert.True(t, strings.Contains(page, "doorlist/v3$help&func=GetTicket&.send=1500000ugnot&eventID=1"), page)
	uassert.True(t, strings.Contains(page, "## Resale desk"), page)
	uassert.True(t, strings.Contains(page, "opens in"), page)
	uassert.False(t, strings.Contains(page, "<b>"), "venue must be sanitized")
	at(t0.Add(2 * time.Minute))
	page = Render("event/1")
	uassert.True(t, strings.Contains(page, "$help&func=BuyListed&.send=1650000ugnot&ticketID=1-1"), page)

	ticket := Render("ticket/1-1")
	uassert.True(t, strings.Contains(ticket, "](data:image/svg+xml;base64,PHN2Zy"), ticket)
	uassert.True(t, strings.Contains(ticket, "on the resale desk for 1.65 GNOT"), ticket)
	uassert.True(t, strings.Contains(ticket, "func=Unlist"), ticket)

	uassert.True(t, strings.Contains(Render("event/1/poster"), "](data:image/svg+xml;base64,PHN2Zy"))
	uassert.True(t, strings.Contains(Render("event/1/guests"), "| [#1]("))
	upage := Render("u/" + alice.String())
	uassert.True(t, strings.Contains(upage, "| [1-1]("), upage)
	uassert.True(t, strings.Contains(upage, "No badges yet"), upage)

	at(eventStart().Add(-20 * time.Minute))
	testing.SetRealm(user(alice))
	testing.SetOriginSend(nil)
	Unlist(cross(cur), "1-1")
	testing.SetRealm(user(host))
	testing.SetOriginSend(nil)
	Admit(cross(cur), id, alice)
	upage = Render("u/" + alice.String())
	uassert.True(t, strings.Contains(upage, "## Badges (1)"), upage)
	ticket = Render("ticket/1-1")
	uassert.True(t, strings.Contains(ticket, "admitted at"), ticket)
	uassert.False(t, strings.Contains(ticket, "func=ReturnTicket"), "a used ticket offers no return")

	// a pipe in a title must not add table cells
	testing.SetRealm(user(bob))
	testing.SetOriginSend(nil)
	CreateEvent(cross(cur), "Party | x | 99 of 99 left | free", "", start, 60, 5, 5_000_000, 1, 0, 0, "")
	uassert.True(t, strings.Contains(Render(""), "Party \\| x"))

	uassert.True(t, strings.Contains(Render("event/9"), "There is no event 9."))
	uassert.True(t, strings.Contains(Render("ticket/9-9"), "No such ticket"))
	uassert.True(t, strings.Contains(Render("ticket/oops"), "No such ticket"))
	uassert.True(t, strings.Contains(Render("u/nope"), "Put your address"))
	host := Render("host")
	uassert.True(t, strings.Contains(host, "$help&func=CreateEvent"), host)
	uassert.True(t, strings.Contains(host, "/p/g1gly3c9dw3wsua4lh23eyth0xdtfpstzdmfk949/doorcode/v2"), host)
}

func TestHelpers(t *testing.T) {
	uassert.Equal(t, "free", priceText(0))
	uassert.Equal(t, "12.05 GNOT", priceText(12_050_000))
	uassert.Equal(t, "10%", bpsText(1000))
	uassert.Equal(t, "2.5%", bpsText(250))
	uassert.Equal(t, "0%", bpsText(0))
	uassert.Equal(t, "a &amp; b &lt;c&gt;", xmlText("a & b <c>", 40))
	uassert.Equal(t, "abc…", xmlText("abcdef", 3))
	uassert.Equal(t, "GAP", initials("Gnomes & Ale: Prague meetup"))
}
