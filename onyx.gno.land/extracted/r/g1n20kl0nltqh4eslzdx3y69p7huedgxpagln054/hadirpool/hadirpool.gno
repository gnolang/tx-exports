// Package hadirpool is HadirPool: anti-no-show RSVP deposits for real-world
// meetups, run entirely in one Gno realm.
//
// The problem: free meetups, classes and community events lose 30-50% of
// RSVPs to no-shows, so organizers overbook, waste food and rooms, and real
// attendees get turned away. HadirPool makes an RSVP cost a small refundable
// deposit:
//
//  1. An organizer creates an event with a deposit (ugnot), a capacity, an
//     RSVP window and a check-in window (both in blocks; Gno has no
//     wall-clock API, so all deadlines are block heights).
//  2. Attendees RSVP by sending exactly the deposit. It is locked in this
//     realm. Cancelling before the RSVP deadline refunds it in full.
//  3. At the door the organizer checks attendees in (CheckIn).
//  4. After the check-in window anyone may call Settle. Checked-in attendees
//     get their deposit back plus an equal share of the no-show deposits.
//     Division dust (a few ugnot) goes to the organizer. If nobody checked
//     in at all, the event is treated as failed and everyone is refunded.
//
// Showing up is therefore strictly better than not showing up, and the
// organizer never custodies anyone's money: every payout is computed and
// sent by the realm from its own balance.
//
// Payment safety follows the documented Gno pattern: payable entry points
// require a direct user call (cur.Previous().IsUserCall()) before reading
// unsafe.OriginSend(), so an intermediate realm or a maketx-run script
// cannot fake a deposit. Non-payable entry points reject attached coins so
// funds can never get stuck. State is final before any banker send
// (checks-effects-interactions).
//
// Built for the Gnome Tavern Hackathon (DoraHacks / Gno.land), Onyx testnet.
// Unofficial project; not affiliated with Gno.land or DoraHacks.
package hadirpool

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

const (
	denom          = "ugnot"
	maxTitleLen    = 80
	maxNameLen     = 40
	maxCapacity    = 200
	maxEvents      = 500
	minDeposit     = 1000      // 0.001 GNOT; below this, gas dwarfs the deposit
	maxDeposit     = 100000000 // 100 GNOT; testnet sanity cap
	maxWindowBlock = 2000000   // ~months of blocks; sanity cap per window
)

type rsvp struct {
	who       address
	name      string
	checkedIn bool
	refunded  bool // deposit already returned (cancel or settle)
}

type event struct {
	id          int
	organizer   address
	title       string
	deposit     int64 // ugnot per attendee
	capacity    int
	rsvpUntil   int64 // block height; RSVP/cancel allowed while height <= rsvpUntil
	settleAfter int64 // block height; Settle allowed while height > settleAfter
	cancelled   bool
	settled     bool
	attendees   []*rsvp
}

var (
	events    []*event
	nextID    = 1
	totalHeld int64 // ugnot currently locked across all events (accounting mirror)
)

// ---------- pure helpers (unit-tested in hadirpool_test.gno) ----------

// splitPool divides the no-show pool equally among checked-in attendees.
// Returns (sharePerAttendee, dust). Dust is always < checkedIn.
func splitPool(noShowTotal int64, checkedIn int) (int64, int64) {
	if checkedIn <= 0 || noShowTotal <= 0 {
		return 0, noShowTotal
	}
	share := noShowTotal / int64(checkedIn)
	return share, noShowTotal - share*int64(checkedIn)
}

// clean strips characters that would break the Markdown Render output.
func clean(s string, maxLen int) string {
	s = strings.TrimSpace(s)
	r := []rune(s)
	if len(r) > maxLen {
		r = r[:maxLen]
	}
	out := ""
	for _, c := range r {
		switch c {
		case '|', '\n', '\r', '<', '>', '`', '[', ']':
			out += " "
		default:
			out += string(c)
		}
	}
	return strings.TrimSpace(out)
}

func validCreate(title string, deposit int64, capacity int, rsvpBlocks, checkinBlocks int64) string {
	if clean(title, maxTitleLen) == "" {
		return "title is empty"
	}
	if deposit < minDeposit || deposit > maxDeposit {
		return "deposit out of range (1000..100000000 ugnot)"
	}
	if capacity < 1 || capacity > maxCapacity {
		return "capacity out of range (1..200)"
	}
	if rsvpBlocks < 1 || rsvpBlocks > maxWindowBlock {
		return "rsvp window out of range"
	}
	if checkinBlocks < 1 || checkinBlocks > maxWindowBlock {
		return "check-in window out of range"
	}
	return ""
}

// ---------- chain helpers ----------

func height() int64 { return int64(runtime.ChainHeight()) }

func mustUserCall(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("hadirpool: call directly from your wallet (maketx call), not through a script or realm")
	}
}

func mustNoCoins() {
	if len(unsafe.OriginSend()) != 0 {
		panic("hadirpool: do not attach coins to this call")
	}
}

// mustExactDeposit verifies the attached envelope is exactly `want` ugnot.
// Caller must have passed mustUserCall first.
func mustExactDeposit(want int64) {
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent.AmountOf(denom) != want {
		panic("hadirpool: attach exactly " + strconv.FormatInt(want, 10) + "ugnot with -send")
	}
}

func send(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{chain.NewCoin(denom, amount)})
	totalHeld -= amount
}

func getEvent(id int) *event {
	for _, e := range events {
		if e.id == id {
			return e
		}
	}
	panic("hadirpool: no such event")
}

func (e *event) find(who address) *rsvp {
	for _, a := range e.attendees {
		if a.who == who && !a.refunded {
			return a
		}
	}
	return nil
}

func (e *event) activeCount() int {
	n := 0
	for _, a := range e.attendees {
		if !a.refunded {
			n++
		}
	}
	return n
}

// ---------- crossing entry points ----------

// CreateEvent opens a new event and returns its ID. Windows are in blocks
// from now: RSVPs close after rsvpBlocks, check-in closes checkinBlocks
// after that, then Settle unlocks.
func CreateEvent(cur realm, title string, depositUgnot int64, capacity int, rsvpBlocks int64, checkinBlocks int64) int {
	mustUserCall(cur)
	mustNoCoins()
	if msg := validCreate(title, depositUgnot, capacity, rsvpBlocks, checkinBlocks); msg != "" {
		panic("hadirpool: " + msg)
	}
	if len(events) >= maxEvents {
		panic("hadirpool: event limit reached")
	}
	h := height()
	e := &event{
		id:          nextID,
		organizer:   cur.Previous().Address(),
		title:       clean(title, maxTitleLen),
		deposit:     depositUgnot,
		capacity:    capacity,
		rsvpUntil:   h + rsvpBlocks,
		settleAfter: h + rsvpBlocks + checkinBlocks,
	}
	nextID++
	events = append(events, e)
	return e.id
}

// RSVP locks your deposit for an event. Attach exactly the event deposit:
// gnokey maketx call ... -func RSVP -args <id> -args "<name>" -send <deposit>ugnot
func RSVP(cur realm, eventID int, name string) {
	mustUserCall(cur)
	e := getEvent(eventID)
	if e.cancelled || e.settled {
		panic("hadirpool: event is closed")
	}
	if height() > e.rsvpUntil {
		panic("hadirpool: RSVP window has closed")
	}
	who := cur.Previous().Address()
	if e.find(who) != nil {
		panic("hadirpool: you already RSVP'd to this event")
	}
	if e.activeCount() >= e.capacity {
		panic("hadirpool: event is full")
	}
	mustExactDeposit(e.deposit)
	e.attendees = append(e.attendees, &rsvp{who: who, name: clean(name, maxNameLen)})
	totalHeld += e.deposit
}

// CancelRSVP refunds your deposit in full, while the RSVP window is open.
func CancelRSVP(cur realm, eventID int) {
	mustUserCall(cur)
	mustNoCoins()
	e := getEvent(eventID)
	if e.cancelled || e.settled {
		panic("hadirpool: event is closed")
	}
	if height() > e.rsvpUntil {
		panic("hadirpool: too late to cancel; deposit settles after check-in")
	}
	a := e.find(cur.Previous().Address())
	if a == nil {
		panic("hadirpool: you have no RSVP for this event")
	}
	a.refunded = true
	send(cur, a.who, e.deposit)
}

// CheckIn marks an attendee as present. Organizer only, any time before
// settlement. The organizer cannot check in an address that never RSVP'd,
// and cannot move money with this call.
func CheckIn(cur realm, eventID int, attendee address) {
	mustUserCall(cur)
	mustNoCoins()
	e := getEvent(eventID)
	if cur.Previous().Address() != e.organizer {
		panic("hadirpool: only the organizer can check attendees in")
	}
	if e.cancelled || e.settled {
		panic("hadirpool: event is closed")
	}
	if height() > e.settleAfter {
		panic("hadirpool: check-in window has closed")
	}
	a := e.find(attendee)
	if a == nil {
		panic("hadirpool: that address has no active RSVP")
	}
	a.checkedIn = true
}

// CancelEvent (organizer only, before the RSVP deadline) refunds every
// active RSVP in full and closes the event.
func CancelEvent(cur realm, eventID int) {
	mustUserCall(cur)
	mustNoCoins()
	e := getEvent(eventID)
	if cur.Previous().Address() != e.organizer {
		panic("hadirpool: only the organizer can cancel the event")
	}
	if e.cancelled || e.settled {
		panic("hadirpool: event is already closed")
	}
	if height() > e.rsvpUntil {
		panic("hadirpool: too late to cancel; use Settle after check-in")
	}
	e.cancelled = true
	for _, a := range e.attendees {
		if !a.refunded {
			a.refunded = true
			send(cur, a.who, e.deposit)
		}
	}
}

// Settle pays everyone out after the check-in window. Anyone may call it.
// Checked-in attendees: deposit back + equal share of no-show deposits.
// Dust to the organizer. Nobody checked in: everyone refunded in full.
func Settle(cur realm, eventID int) {
	mustUserCall(cur)
	mustNoCoins()
	e := getEvent(eventID)
	if e.cancelled || e.settled {
		panic("hadirpool: event is already closed")
	}
	if height() <= e.settleAfter {
		panic("hadirpool: check-in window is still open")
	}
	e.settled = true // final before any send

	checked, noShow := 0, 0
	for _, a := range e.attendees {
		if a.refunded {
			continue
		}
		if a.checkedIn {
			checked++
		} else {
			noShow++
		}
	}
	if checked == 0 {
		for _, a := range e.attendees {
			if !a.refunded {
				a.refunded = true
				send(cur, a.who, e.deposit)
			}
		}
		return
	}
	share, dust := splitPool(int64(noShow)*e.deposit, checked)
	for _, a := range e.attendees {
		if a.refunded {
			continue
		}
		a.refunded = true
		if a.checkedIn {
			send(cur, a.who, e.deposit+share)
		}
	}
	send(cur, e.organizer, dust)
}

// ---------- read-only views ----------

func EventCount() int { return len(events) }

func TotalHeldUgnot() int64 { return totalHeld }

func status(e *event) string {
	switch {
	case e.cancelled:
		return "cancelled (all refunded)"
	case e.settled:
		return "settled"
	case height() <= e.rsvpUntil:
		return "RSVP open"
	case height() <= e.settleAfter:
		return "check-in open"
	default:
		return "ready to settle"
	}
}

// EventSummary is a one-line machine/human readable summary of one event.
func EventSummary(eventID int) string {
	e := getEvent(eventID)
	checked := 0
	for _, a := range e.attendees {
		if !a.refunded && a.checkedIn {
			checked++
		}
	}
	return "event " + strconv.Itoa(e.id) + " | " + e.title +
		" | status=" + status(e) +
		" | deposit=" + strconv.FormatInt(e.deposit, 10) + "ugnot" +
		" | rsvps=" + strconv.Itoa(e.activeCount()) + "/" + strconv.Itoa(e.capacity) +
		" | checkedIn=" + strconv.Itoa(checked) +
		" | rsvpUntilHeight=" + strconv.FormatInt(e.rsvpUntil, 10) +
		" | settleAfterHeight=" + strconv.FormatInt(e.settleAfter, 10) +
		" | organizer=" + e.organizer.String()
}
