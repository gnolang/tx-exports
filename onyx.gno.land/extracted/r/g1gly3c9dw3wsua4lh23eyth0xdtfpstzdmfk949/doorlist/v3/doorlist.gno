// Package doorlist runs events on gno.land: tickets, a waitlist, a capped
// resale desk, check-in at the door with a rotating QR code, and attendance
// badges other realms can read.
//
// Anyone can host an event. Guests take a ticket (free, or paid in ugnot
// held by this realm until the event is over); every ticket is a GRC721
// token. At the venue the host shows a door screen whose QR code changes
// every few seconds; scanning it opens a gnoweb transaction link that checks
// the guest in. A code is only good while it is on screen, so an admission
// means the guest was seen at the door, not that they admitted themselves.
//
// v3 keeps tickets on sale until the end of the event (no waitlist once it
// has started), so standing events and latecomers at the door work; it
// changes nothing else.
//
// v2 adds to v1: GRC721 tickets, a resale desk with a price cap and a
// listing delay, a tickets-per-address limit that counts resales, a
// no-show fee chosen by the host (the rest of a no-show's price comes back),
// and Discard, which frees a used ticket's storage deposit after the event.
package doorlist

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1gly3c9dw3wsua4lh23eyth0xdtfpstzdmfk949/agenda"
	"gno.land/p/g1gly3c9dw3wsua4lh23eyth0xdtfpstzdmfk949/doorcode/v2"
	"gno.land/p/g1gly3c9dw3wsua4lh23eyth0xdtfpstzdmfk949/feedback"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Limits keep every call's gas and storage bounded.
const (
	maxTitle       = 80
	maxVenue       = 120
	maxDescription = 2000
	maxCoHosts     = 10
	maxCapacity    = 5000
	maxWaitlist    = 1000
	maxTicketsPer  = 10                  // tickets one address may hold, at most
	maxMarkupBps   = 5000                // resale at most 50% over face value
	maxDuration    = 120 * 24 * 60       // minutes
	maxPrice       = 100_000_000_000_000 // ugnot, so fees and caps stay far from int64 limits
	doorEarly      = 3 * time.Hour       // a door may open this long before the start
	handEarly      = 30 * time.Minute    // hosts may admit by hand this long before the start
	denom          = "ugnot"

	// ListDelay is how long a resale listing waits before anyone can buy it,
	// so a seller cannot list and sell to a chosen buyer in one go.
	ListDelay = 60 * time.Second
)

// Status of a ticket.
type Status int

const (
	Active     Status = iota // holds a seat
	Waitlisted               // waits for a seat; payment held
	Admitted                 // checked in at the door, or by a host
)

func (s Status) String() string {
	switch s {
	case Active:
		return "ticket"
	case Waitlisted:
		return "waitlist"
	case Admitted:
		return "admitted"
	}
	return "?"
}

// Ticket is one seat (or waitlist place) and one GRC721 token. Returned,
// refunded and discarded tickets are burned and deleted.
type Ticket struct {
	ID         string // "<event>-<number>", also the GRC721 token id
	EventID    int
	Number     int
	Holder     address
	Paid       int64 // face value held in escrow
	Status     Status
	TakenAt    time.Time
	AdmittedAt time.Time
	AdmittedBy string // "door", or the admitting host's address
	Confirmed  bool   // a door check-in, or a hand admission its holder confirmed

	Listed    bool
	ListPrice int64
	ListedAt  time.Time
}

// attendance is what is left of a guest's admissions once tickets are gone.
type attendance struct {
	count int    // admitted tickets
	door  int    // of which checked in with a door code
	by    string // how the first one got in
}

// feedbackWindow is how long after the end attendees can still rate.
const feedbackWindow = 30 * 24 * time.Hour

// Event is one gathering.
type Event struct {
	ID          int
	Title       string
	Venue       string
	Description string
	Start       time.Time
	End         time.Time
	Capacity    int
	Price       int64 // ugnot per ticket, 0 for free
	MaxPerAddr  int   // tickets one address may hold, resales included
	MarkupBps   int64 // resale cap over face value, in hundredths of a percent
	NoShowBps   int64 // share of the price a no-show leaves to the owner
	Owner       address
	CoHosts     []address
	Cancelled   bool
	CancelNote  string
	CreatedAt   time.Time

	tickets   avl.Tree // padded number -> *Ticket
	held      avl.Tree // holder -> *[]int, numbers of live tickets
	listed    avl.Tree // padded number -> *Ticket, the resale desk
	attendees avl.Tree // address -> *attendance
	minted    int
	waitlist  []int // ticket numbers in waitlist order
	seats     int   // Active + Admitted
	admitted  int
	byHand    int
	door      *doorcode.Door
	agenda    agenda.Agenda    // sessions and talk proposals
	ratings   feedback.Ratings // session ratings, by door-verified attendees
	polls     feedback.Polls   // hosts' polls, voted by door-verified attendees

	// ugnot accounting: the realm holds paidActive + paidWaitlist +
	// paidAdmitted + paidHand + fee*noShowsRefunded - withdrawn for this event.
	// paidHand is what hand-admitted tickets paid until their holders confirm:
	// the owner earns only the no-show fee on it unless they do.
	paidActive      int64
	paidWaitlist    int64
	paidAdmitted    int64
	paidHand        int64
	unconfirmed     int // hand-admitted tickets not confirmed by their holders
	withdrawn       int64
	active          int // Active tickets not yet admitted
	noShowsRefunded int
}

var (
	events   avl.Tree // padded id -> *Event
	byEnd    avl.Tree // padded end unix + id -> *Event, for "coming up"
	lastID   int
	badges   avl.Tree // address -> *[]int, event ids attended
	holdings avl.Tree // address -> *[]int, event ids the address has held tickets for
)

// ---- hosting ----

// CreateEvent publishes a new event and returns its id. start is RFC 3339
// with a UTC offset, for example 2026-12-16T18:30:00+01:00. price is in
// ugnot per ticket (0 makes the event free). maxPerAddr caps the tickets one
// address may hold (1 to 10). markupBps caps resale prices over face value
// (0 to 5000, i.e. up to 50%). noShowBps is the share of the price the owner
// keeps from a ticket that is never used (0 to 10000); the rest goes back to
// its holder after the end.
func CreateEvent(cur realm, title, venue, start string, durationMinutes, capacity int, price int64,
	maxPerAddr int, markupBps, noShowBps int64, description string) int {
	owner := cur.Previous().Address()
	t, err := time.Parse(time.RFC3339, strings.TrimSpace(start))
	if err != nil {
		panic("start must look like 2026-12-16T18:30:00+01:00")
	}
	if !t.After(time.Now()) {
		panic("start must be in the future")
	}
	if t.After(time.Now().Add(5 * 365 * 24 * time.Hour)) {
		panic("start must be within five years")
	}
	if durationMinutes < 1 || durationMinutes > maxDuration {
		panic("duration must be 1 minute to 120 days")
	}
	if capacity < 1 || capacity > maxCapacity {
		panic(ufmt.Sprintf("capacity must be 1 to %d", maxCapacity))
	}
	if price < 0 || price > maxPrice {
		panic("price out of range")
	}
	if maxPerAddr < 1 || maxPerAddr > maxTicketsPer {
		panic(ufmt.Sprintf("tickets per address must be 1 to %d", maxTicketsPer))
	}
	if markupBps < 0 || markupBps > maxMarkupBps {
		panic("resale markup must be 0 to 5000 (50%)")
	}
	if noShowBps < 0 || noShowBps > 10000 {
		panic("no-show fee must be 0 to 10000 (100%)")
	}
	e := &Event{
		Owner:      owner,
		Start:      t,
		End:        t.Add(time.Duration(durationMinutes) * time.Minute),
		Capacity:   capacity,
		Price:      price,
		MaxPerAddr: maxPerAddr,
		MarkupBps:  markupBps,
		NoShowBps:  noShowBps,
		CreatedAt:  time.Now(),
	}
	e.setText(title, venue, description) // validates before anything is stored
	lastID++
	e.ID = lastID
	events.Set(key(e.ID), e)
	byEnd.Set(endKey(e), e)
	chain.Emit("EventCreated", "id", strconv.Itoa(e.ID), "owner", owner.String())
	return e.ID
}

// UpdateEvent changes the text of an event before it starts.
func UpdateEvent(cur realm, eventID int, title, venue, description string) {
	e := mustEvent(eventID)
	e.mustBeOwner(cur.Previous().Address())
	e.mustBeUpcoming()
	e.setText(title, venue, description)
}

// AddCoHost lets another address open the door and admit guests.
func AddCoHost(cur realm, eventID int, addr address) {
	e := mustEvent(eventID)
	e.mustBeOwner(cur.Previous().Address())
	if !addr.IsValid() {
		panic("invalid address")
	}
	if e.IsHost(addr) {
		panic("already a host")
	}
	if len(e.CoHosts) >= maxCoHosts {
		panic("too many co-hosts")
	}
	e.CoHosts = append(e.CoHosts, addr)
}

// RemoveCoHost takes a co-host off the event.
func RemoveCoHost(cur realm, eventID int, addr address) {
	e := mustEvent(eventID)
	e.mustBeOwner(cur.Previous().Address())
	for i, a := range e.CoHosts {
		if a == addr {
			e.CoHosts = append(e.CoHosts[:i], e.CoHosts[i+1:]...)
			return
		}
	}
	panic("not a co-host")
}

// AddSession puts a session on the programme. start is RFC 3339 like the
// event's; track is the room or stream ("" for a single track); speakerAddr
// may be empty.
func AddSession(cur realm, eventID int, title, speaker, track, start string, minutes int, speakerAddr address, abstract string) int {
	e := mustEvent(eventID)
	e.mustBeHost(cur.Previous().Address())
	if speakerAddr != "" && !speakerAddr.IsValid() {
		panic("invalid speaker address")
	}
	ss, err := e.agenda.AddSession(title, speaker, track, speakerAddr, e.sessionTime(start), minutes, abstract)
	if err != nil {
		panic(err.Error())
	}
	return ss.ID
}

// RemoveSession takes a session off the programme.
func RemoveSession(cur realm, eventID, sessionID int) {
	e := mustEvent(eventID)
	e.mustBeHost(cur.Previous().Address())
	if err := e.agenda.RemoveSession(sessionID); err != nil {
		panic(err.Error())
	}
}

// ProposeSession offers a talk; anyone can, before the event ends. The
// hosts accept it into the programme or reject it.
func ProposeSession(cur realm, eventID int, title, speaker string, minutes int, abstract string) int {
	e := mustEvent(eventID)
	e.mustBeLive()
	p, err := e.agenda.Propose(cur.Previous().Address(), title, speaker, minutes, abstract, time.Now())
	if err != nil {
		panic(err.Error())
	}
	chain.Emit("Proposed", "id", strconv.Itoa(e.ID), "proposal", strconv.Itoa(p.ID))
	return p.ID
}

// AcceptProposal puts a proposal on the programme at start, in track.
func AcceptProposal(cur realm, eventID, proposalID int, track, start string) int {
	e := mustEvent(eventID)
	e.mustBeHost(cur.Previous().Address())
	ss, err := e.agenda.Accept(proposalID, track, e.sessionTime(start))
	if err != nil {
		panic(err.Error())
	}
	return ss.ID
}

// RejectProposal declines a proposal, with an optional note for its author.
func RejectProposal(cur realm, eventID, proposalID int, note string) {
	e := mustEvent(eventID)
	e.mustBeHost(cur.Previous().Address())
	if err := e.agenda.Reject(proposalID, note); err != nil {
		panic(err.Error())
	}
}

// RateSession gives a session 1 to 5 stars. Only guests checked in with a
// door code can rate, once the session has started and until 30 days after
// the event; rating again replaces the earlier rating.
func RateSession(cur realm, eventID, sessionID, stars int) {
	e := mustEvent(eventID)
	voter := cur.Previous().Address()
	e.mustBeDoorVerified(voter)
	ss, ok := e.agenda.Session(sessionID)
	if !ok {
		panic("no such session")
	}
	now := time.Now()
	if now.Before(ss.Start) {
		panic("this session has not started yet")
	}
	if !now.Before(e.End.Add(feedbackWindow)) {
		panic("feedback for this event has closed")
	}
	if err := e.ratings.Rate(strconv.Itoa(sessionID), voter, stars); err != nil {
		panic(err.Error())
	}
}

// CreatePoll asks door-verified attendees a question. options are separated
// by "|"; the poll stays open for hours (1 to 720).
func CreatePoll(cur realm, eventID int, question, options string, hours int) int {
	e := mustEvent(eventID)
	e.mustBeHost(cur.Previous().Address())
	if e.Cancelled {
		panic("the event was cancelled")
	}
	if hours < 1 || hours > 720 {
		panic("a poll stays open 1 to 720 hours")
	}
	p, err := e.polls.Create(question, strings.Split(options, "|"), time.Now().Add(time.Duration(hours)*time.Hour))
	if err != nil {
		panic(err.Error())
	}
	return p.ID
}

// Vote answers a poll (1-based option). Only guests checked in with a door
// code can vote, once each.
func Vote(cur realm, eventID, pollID, option int) {
	e := mustEvent(eventID)
	voter := cur.Previous().Address()
	e.mustBeDoorVerified(voter)
	if err := e.polls.Vote(pollID, voter, option, time.Now()); err != nil {
		panic(err.Error())
	}
}

// CancelEvent calls the event off before anyone has been admitted. Every
// ticket can then be refunded in full with Refund.
func CancelEvent(cur realm, eventID int, note string) {
	e := mustEvent(eventID)
	e.mustBeOwner(cur.Previous().Address())
	if e.Cancelled {
		panic("already cancelled")
	}
	if e.admitted > 0 {
		panic("guests are already inside")
	}
	if !time.Now().Before(e.End) {
		panic("the event is over")
	}
	e.Cancelled = true
	e.CancelNote = clean(note, 200)
	e.door = nil
	byEnd.Remove(endKey(e))
	chain.Emit("EventCancelled", "id", strconv.Itoa(e.ID))
}

// OpenDoor starts check-in. anchor is the end of the door screen's hash
// chain (see package doorcode); opensUnix is when its first slot starts.
// Opening again with a new anchor replaces the old door.
func OpenDoor(cur realm, eventID int, anchor string, opensUnix, slotSeconds int64, slots int) {
	e := mustEvent(eventID)
	e.mustBeHost(cur.Previous().Address())
	e.mustBeLive()
	opens := time.Unix(opensUnix, 0)
	if opens.Before(e.Start.Add(-doorEarly)) {
		panic("the door can open at most 3 hours before the start")
	}
	if opens.Before(time.Now().Add(-10 * time.Minute)) {
		panic("opensUnix is in the past; is the door screen's clock right?")
	}
	if !opens.Before(e.End) {
		panic("the door must open before the event ends")
	}
	d, err := doorcode.New(strings.ToLower(strings.TrimSpace(anchor)), opens, slotSeconds, slots)
	if err != nil {
		panic(err.Error())
	}
	e.door = d
	chain.Emit("DoorOpened", "id", strconv.Itoa(e.ID), "closes", d.Closes().UTC().Format(time.RFC3339))
}

// CloseDoor ends check-in by door code. Hosts can still Admit guests.
func CloseDoor(cur realm, eventID int) {
	e := mustEvent(eventID)
	e.mustBeHost(cur.Previous().Address())
	e.door = nil
}

// Admit checks one of a guest's tickets in by hand, for someone without a
// phone, from 30 minutes before the start. The guest list shows who was
// admitted by hand. A hand admission is the host's word: the owner earns the
// ticket's full price only once its holder confirms it (Confirm), and
// otherwise the same no-show fee as an unused ticket.
func Admit(cur realm, eventID int, guest address) string {
	host := cur.Previous().Address()
	e := mustEvent(eventID)
	e.mustBeHost(host)
	e.mustBeLive()
	if time.Now().Before(e.Start.Add(-handEarly)) {
		panic("hosts can admit by hand from 30 minutes before the start")
	}
	if guest == host {
		panic("hosts cannot admit themselves")
	}
	t := e.admit(guest, host.String())
	return t.ID
}

// Confirm is a guest agreeing that a host admitted them by hand. It releases
// the ticket's full price to the owner. A door check-in needs no confirming.
func Confirm(cur realm, ticketID string) {
	e, t := mustTicket(ticketID)
	t.mustBeHeldBy(cur.Previous().Address())
	if t.Status != Admitted || t.Confirmed {
		panic("nothing to confirm")
	}
	t.Confirmed = true
	e.unconfirmed--
	e.paidHand -= t.Paid
	e.paidAdmitted += t.Paid
	chain.Emit("Confirmed", "ticket", t.ID)
}

// Revoke takes an admission back before the event ends, for example when
// more people checked in than came through the door. The ticket stays with
// its holder and may be admitted again.
func Revoke(cur realm, ticketID string) {
	e, t := mustTicket(ticketID)
	e.mustBeHost(cur.Previous().Address())
	e.mustBeLive()
	if t.Status != Admitted {
		panic("this ticket is not admitted")
	}
	wasDoor := t.AdmittedBy == "door"
	if !wasDoor {
		e.byHand--
	}
	if t.Confirmed {
		e.paidAdmitted -= t.Paid
	} else {
		e.unconfirmed--
		e.paidHand -= t.Paid
	}
	t.Status = Active
	t.AdmittedAt = time.Time{}
	t.AdmittedBy = ""
	t.Confirmed = false
	e.admitted--
	e.active++
	e.paidActive += t.Paid
	e.unattend(t.Holder, wasDoor)
	chain.Emit("Revoked", "ticket", t.ID)
}

// Withdraw sends the owner what the event has earned, once it is over: the
// price of every admitted ticket and the no-show fee of every unused one.
// Until the end the money stays in the realm.
func Withdraw(cur realm, eventID int) int64 {
	owner := cur.Previous().Address()
	e := mustEvent(eventID)
	e.mustBeOwner(owner)
	amount := e.Withdrawable(time.Now())
	if amount <= 0 {
		panic("nothing to withdraw")
	}
	e.withdrawn += amount
	pay(cur, owner, amount)
	chain.Emit("Withdrawn", "id", strconv.Itoa(e.ID), "amount", strconv.FormatInt(amount, 10))
	return amount
}

// ---- guests ----

// GetTicket takes a seat, or a waitlist place when the event is full, and
// returns the ticket id. Paid events need the exact price attached (-send),
// from a direct call.
func GetTicket(cur realm, eventID int) string {
	e := mustEvent(eventID)
	e.mustBeLive() // on sale until the end, so latecomers can buy at the door
	started := !time.Now().Before(e.Start)
	holder := cur.Previous().Address()
	mustPay(cur, e.Price)
	if e.holding(holder) >= e.MaxPerAddr {
		panic(ufmt.Sprintf("one address may hold %d ticket(s) for this event", e.MaxPerAddr))
	}
	if e.tickets.Size() >= e.Capacity+maxWaitlist {
		panic("sold out and the waitlist is full")
	}
	status := Active
	if e.seats >= e.Capacity {
		if started {
			panic("sold out: no waitlist once the event has started")
		}
		if len(e.waitlist) >= maxWaitlist {
			panic("sold out and the waitlist is full")
		}
		status = Waitlisted
	}
	e.minted++
	t := &Ticket{
		ID:      strconv.Itoa(e.ID) + "-" + strconv.Itoa(e.minted),
		EventID: e.ID,
		Number:  e.minted,
		Holder:  holder,
		Paid:    e.Price,
		Status:  status,
		TakenAt: time.Now(),
	}
	mint(t)
	e.tickets.Set(key(t.Number), t)
	e.hold(holder, t.Number)
	if status == Active {
		e.seats++
		e.active++
		e.paidActive += t.Paid
	} else {
		e.waitlist = append(e.waitlist, t.Number)
		e.paidWaitlist += t.Paid
	}
	addTo(&holdings, holder, e.ID)
	chain.Emit("Ticket", "ticket", t.ID, "holder", holder.String(), "status", status.String())
	return t.ID
}

// ReturnTicket gives a seat or waitlist place back before the start, with a
// full refund. The first ticket on the waitlist takes the freed seat.
func ReturnTicket(cur realm, ticketID string) {
	e, t := mustTicket(ticketID)
	e.mustBeUpcoming()
	t.mustBeHeldBy(cur.Previous().Address())
	switch t.Status {
	case Active:
		e.seats--
		e.active--
		e.paidActive -= t.Paid
		e.promote()
	case Waitlisted:
		e.removeFromWaitlist(t.Number)
		e.paidWaitlist -= t.Paid
	default:
		panic("an admitted ticket cannot be returned")
	}
	e.drop(t)
	if t.Paid > 0 {
		pay(cur, t.Holder, t.Paid)
	}
}

// Refund pays back a ticket and burns it:
//   - of a cancelled event: in full;
//   - a waitlist place that never became a seat, once the event has started:
//     in full;
//   - a seat that was never used, or that a host admitted by hand without its
//     holder confirming, once the event is over: the price minus the event's
//     no-show fee.
func Refund(cur realm, ticketID string) int64 {
	e, t := mustTicket(ticketID)
	t.mustBeHeldBy(cur.Previous().Address())
	now := time.Now()
	var amount int64
	switch {
	case e.Cancelled && t.Status == Active:
		e.seats--
		e.active--
		e.paidActive -= t.Paid
		amount = t.Paid
	case (e.Cancelled || !now.Before(e.Start)) && t.Status == Waitlisted:
		e.removeFromWaitlist(t.Number)
		e.paidWaitlist -= t.Paid
		amount = t.Paid
	case !now.Before(e.End) && t.Status == Active:
		e.seats--
		e.active--
		e.paidActive -= t.Paid
		e.noShowsRefunded++
		amount = t.Paid - e.noShowFee()
	case !now.Before(e.End) && t.Status == Admitted && !t.Confirmed:
		// admitted by a host's word only: refunded like an unused seat; the
		// attendance stays
		e.seats--
		e.unconfirmed--
		e.paidHand -= t.Paid
		e.noShowsRefunded++
		amount = t.Paid - e.noShowFee()
	default:
		panic("nothing to refund yet")
	}
	e.drop(t)
	if amount > 0 {
		pay(cur, t.Holder, amount)
	}
	chain.Emit("Refunded", "ticket", t.ID, "amount", strconv.FormatInt(amount, 10))
	return amount
}

// Discard burns a used ticket after the event and frees its storage, whose
// deposit the chain pays back to the caller. The attendance stays.
func Discard(cur realm, ticketID string) {
	e, t := mustTicket(ticketID)
	t.mustBeHeldBy(cur.Previous().Address())
	if t.Status != Admitted {
		panic("only an admitted ticket can be discarded; unused ones are refunded")
	}
	if time.Now().Before(e.End) {
		panic("tickets can be discarded once the event is over")
	}
	e.drop(t)
	chain.Emit("Discarded", "ticket", t.ID)
}

// CheckIn admits one of the caller's tickets with the code from the door
// screen. The door screen's QR code is a gnoweb link to this function with
// the code filled in. Returns the ticket id.
func CheckIn(cur realm, eventID int, code string) string {
	guest := cur.Previous().Address()
	e := mustEvent(eventID)
	e.mustBeLive()
	if e.door == nil {
		panic("the door is not open")
	}
	e.nextToAdmit(guest) // check the ticket before spending the code
	if _, err := e.door.Check(strings.ToLower(strings.TrimSpace(code)), time.Now()); err != nil {
		panic(err.Error())
	}
	return e.admit(guest, "door").ID
}

// ---- resale desk ----

// List puts the caller's ticket on the event's resale desk, before the
// start. The price may be at most face value plus the event's markup; on a
// free event it must be 0. Buyers can take it ListDelay after listing.
func List(cur realm, ticketID string, price int64) {
	e, t := mustTicket(ticketID)
	t.mustBeHeldBy(cur.Previous().Address())
	e.mustBeUpcoming()
	if t.Status != Active {
		panic("only a seat that has not been used can be resold")
	}
	if price < 0 || price > e.ResaleCap() {
		panic(ufmt.Sprintf("list at 0 to %d%s: face value plus at most %s", e.ResaleCap(), denom, bpsText(e.MarkupBps)))
	}
	t.Listed = true
	t.ListPrice = price
	t.ListedAt = time.Now()
	e.listed.Set(key(t.Number), t)
	chain.Emit("Listed", "ticket", t.ID, "price", strconv.FormatInt(price, 10))
}

// Unlist takes the caller's ticket off the resale desk.
func Unlist(cur realm, ticketID string) {
	e, t := mustTicket(ticketID)
	t.mustBeHeldBy(cur.Previous().Address())
	if !t.Listed {
		panic("the ticket is not listed")
	}
	e.unlist(t)
}

// BuyListed buys a ticket from the resale desk, once the listing has waited
// ListDelay, before the start. The caller attaches exactly the listed price,
// which goes straight to the seller; the face value stays in escrow with the
// ticket, so refunds and the owner's pay follow the ticket.
func BuyListed(cur realm, ticketID string) {
	e, t := mustTicket(ticketID)
	e.mustBeUpcoming()
	buyer := cur.Previous().Address()
	seller := t.Holder
	switch {
	case !t.Listed:
		panic("the ticket is not on the resale desk")
	case buyer == seller:
		panic("this is your own listing")
	case time.Now().Before(t.ListedAt.Add(ListDelay)):
		panic("this listing opens to buyers a minute after it was posted")
	case e.holding(buyer) >= e.MaxPerAddr:
		panic(ufmt.Sprintf("one address may hold %d ticket(s) for this event", e.MaxPerAddr))
	}
	price := t.ListPrice
	mustPay(cur, price)
	e.unlist(t)
	handOver(t, seller, buyer)
	e.unhold(seller, t.Number)
	e.hold(buyer, t.Number)
	t.Holder = buyer
	addTo(&holdings, buyer, e.ID)
	if price > 0 {
		pay(cur, seller, price)
	}
	chain.Emit("Resold", "ticket", t.ID, "seller", seller.String(), "buyer", buyer.String(), "price", strconv.FormatInt(price, 10))
}

// ---- reading, for Render and for other realms ----

// HasAttended reports whether addr was admitted to the event.
func HasAttended(eventID int, addr address) bool {
	e := getEvent(eventID)
	return e != nil && e.attendance(addr) != nil
}

// AttendanceCount is the number of events addr has been admitted to,
// whoever hosted them. Anyone can host an event and admit friends, so a
// realm that gives something away should count only hosts it trusts, with
// AttendedHostedBy.
func AttendanceCount(addr address) int {
	return len(listOf(&badges, addr))
}

// AttendedHostedBy is the number of events owned by host that addr has been
// admitted to.
func AttendedHostedBy(addr, host address) int {
	n := 0
	for _, id := range listOf(&badges, addr) {
		if e := getEvent(id); e != nil && e.Owner == host {
			n++
		}
	}
	return n
}

// EventsAttended lists the ids of events addr has been admitted to, oldest first.
func EventsAttended(addr address) []int {
	return append([]int(nil), listOf(&badges, addr)...)
}

// AdmittedBy says how addr first got in: "door" for a door code, the host's
// address for a hand admission, "" if not admitted.
func AdmittedBy(eventID int, addr address) string {
	e := getEvent(eventID)
	if e == nil {
		return ""
	}
	if a := e.attendance(addr); a != nil {
		return a.by
	}
	return ""
}

// DoorVerified reports whether addr was checked in at the event with a door
// code, not only by a host's hand. Ratings and polls are limited to them.
func DoorVerified(eventID int, addr address) bool {
	e := getEvent(eventID)
	if e == nil {
		return false
	}
	a := e.attendance(addr)
	return a != nil && a.door > 0
}

// SessionRating returns a session's mean rating times ten and the number of
// ratings.
func SessionRating(eventID, sessionID int) (tenths, count int) {
	e := getEvent(eventID)
	if e == nil {
		return 0, 0
	}
	return e.ratings.Average(strconv.Itoa(sessionID))
}

// PollResult returns a poll's question, options and vote counts.
func PollResult(eventID, pollID int) (question string, options []string, counts []int) {
	e := getEvent(eventID)
	if e == nil {
		return "", nil, nil
	}
	p, ok := e.polls.Get(pollID)
	if !ok {
		return "", nil, nil
	}
	return p.Question, p.Options, p.Counts
}

// EventICS is the event, and every session of its programme, as an
// iCalendar file (RFC 5545).
func EventICS(eventID int) string {
	e := mustEvent(eventID)
	var b strings.Builder
	b.WriteString("BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//Doorlist//gno.land//EN\r\nCALSCALE:GREGORIAN\r\n")
	vevent(&b, "doorlist-"+strconv.Itoa(e.ID)+"@gno.land", e.Title, e.Venue, e.Description, e.Start, e.End, e.Cancelled)
	for _, ss := range e.agenda.Sessions() {
		desc := ss.Abstract
		if ss.Speaker != "" {
			desc = ss.Speaker + ". " + desc
		}
		where := e.Venue
		if ss.Track != "" {
			where = ss.Track + ", " + e.Venue
		}
		vevent(&b, "doorlist-"+strconv.Itoa(e.ID)+"-s"+strconv.Itoa(ss.ID)+"@gno.land", ss.Title, where, desc, ss.Start, ss.End(), e.Cancelled)
	}
	b.WriteString("END:VCALENDAR\r\n")
	return b.String()
}

// GuestsCSV lists the event's tickets for its organisers: ticket, holder,
// state, how and when it was admitted.
func GuestsCSV(eventID int) string {
	e := mustEvent(eventID)
	var b strings.Builder
	b.WriteString("ticket,holder,state,admitted_by,admitted_at_utc,confirmed\n")
	e.tickets.Iterate("", "", func(_ string, v any) bool {
		t := v.(*Ticket)
		at := ""
		if t.Status == Admitted {
			at = t.AdmittedAt.UTC().Format(time.RFC3339)
		}
		b.WriteString(t.ID + "," + t.Holder.String() + "," + t.Status.String() + "," + t.AdmittedBy + "," + at + "," +
			strconv.FormatBool(t.Confirmed) + "\n")
		return false
	})
	return b.String()
}

// HasTicket reports whether addr holds a seat (used or not) for the event.
func HasTicket(eventID int, addr address) bool {
	e := getEvent(eventID)
	if e == nil {
		return false
	}
	for _, n := range e.heldBy(addr) {
		if t := e.ticket(n); t != nil && (t.Status == Active || t.Status == Admitted) {
			return true
		}
	}
	return false
}

// TicketsOf lists the ids of the tickets addr holds for the event.
func TicketsOf(eventID int, addr address) []string {
	e := getEvent(eventID)
	if e == nil {
		return nil
	}
	var out []string
	for _, n := range e.heldBy(addr) {
		out = append(out, strconv.Itoa(e.ID)+"-"+strconv.Itoa(n))
	}
	return out
}

// TicketStatus returns a ticket's holder and status ("ticket", "waitlist",
// "admitted"), and whether it is on the resale desk; ok is false for an
// unknown, refunded or discarded ticket.
func TicketStatus(ticketID string) (holder address, status string, listed bool, ok bool) {
	e, t := findTicket(ticketID)
	if e == nil || t == nil {
		return "", "", false, false
	}
	return t.Holder, t.Status.String(), t.Listed, true
}

// IsHost reports whether addr owns or co-hosts the event.
func IsHost(eventID int, addr address) bool {
	e := getEvent(eventID)
	return e != nil && e.IsHost(addr)
}

// EventOwner returns the owner of an event, or "" for an unknown id.
func EventOwner(eventID int) address {
	e := getEvent(eventID)
	if e == nil {
		return ""
	}
	return e.Owner
}

// EventTitle returns the event's title, or "" for an unknown id.
func EventTitle(eventID int) string {
	e := getEvent(eventID)
	if e == nil {
		return ""
	}
	return e.Title
}

// Stats returns seat and attendance counts of an event.
func Stats(eventID int) (capacity, seats, waitlist, admitted int) {
	e := getEvent(eventID)
	if e == nil {
		return 0, 0, 0, 0
	}
	return e.Capacity, e.seats, len(e.waitlist), e.admitted
}

// InEscrow is the ugnot the realm holds for an event: what guests could
// still get back plus what the owner has earned and not withdrawn.
func InEscrow(eventID int) int64 {
	e := getEvent(eventID)
	if e == nil {
		return 0
	}
	return e.paidActive + e.paidWaitlist + e.paidAdmitted + e.paidHand + e.noShowFee()*int64(e.noShowsRefunded) - e.withdrawn
}

// DoorWindow returns the open door's anchor, first slot start, end and slot
// length, all empty when no door is open. The door screen polls it to see
// that its OpenDoor transaction went through.
func DoorWindow(eventID int) (anchor string, opensUnix, closesUnix, slotSeconds int64) {
	e := getEvent(eventID)
	if e == nil || e.door == nil {
		return "", 0, 0, 0
	}
	return e.door.AnchorHex(), e.door.Opens().Unix(), e.door.Closes().Unix(), e.door.SlotSeconds()
}

// IsHost reports whether addr owns or co-hosts the event.
func (e *Event) IsHost(addr address) bool {
	if addr == e.Owner {
		return true
	}
	for _, a := range e.CoHosts {
		if a == addr {
			return true
		}
	}
	return false
}

// Withdrawable is what the owner could withdraw at time now.
func (e *Event) Withdrawable(now time.Time) int64 {
	if e.Cancelled || now.Before(e.End) {
		return 0 // cancelling needs no admissions, so a cancelled event earned nothing
	}
	return e.paidAdmitted + e.noShowFee()*int64(e.active+e.unconfirmed+e.noShowsRefunded) - e.withdrawn
}

// ResaleCap is the highest price a ticket may be listed at.
func (e *Event) ResaleCap() int64 {
	return e.Price + bpsOf(e.Price, e.MarkupBps)
}

func (e *Event) noShowFee() int64 {
	return bpsOf(e.Price, e.NoShowBps)
}

// bpsOf is amount*bps/10000 without the intermediate product overflowing.
func bpsOf(amount, bps int64) int64 {
	return amount/10000*bps + amount%10000*bps/10000
}

// ---- internals ----

// nextToAdmit picks the caller's ticket that a check-in would use: the
// lowest-numbered seat not yet used and not on the resale desk. Resale
// closes at the start, so from then on a listing no longer holds a seat back.
func (e *Event) nextToAdmit(guest address) *Ticket {
	var listed, waiting, in bool
	started := !time.Now().Before(e.Start)
	for _, n := range e.heldBy(guest) {
		t := e.ticket(n)
		switch {
		case t == nil:
		case t.Status == Active && (!t.Listed || started):
			return t
		case t.Status == Active:
			listed = true
		case t.Status == Waitlisted:
			waiting = true
		case t.Status == Admitted:
			in = true
		}
	}
	switch {
	case listed:
		panic("your ticket is on the resale desk: take it off first")
	case in:
		panic("you are already in")
	case waiting:
		panic("you are on the waitlist, not yet holding a seat")
	}
	panic("you need a ticket for this event")
}

func (e *Event) admit(guest address, by string) *Ticket {
	t := e.nextToAdmit(guest)
	if t.Listed {
		e.unlist(t)
	}
	t.Status = Admitted
	t.AdmittedAt = time.Now()
	t.AdmittedBy = by
	t.Confirmed = by == "door"
	e.admitted++
	e.active--
	e.paidActive -= t.Paid
	if t.Confirmed {
		e.paidAdmitted += t.Paid
	} else {
		e.byHand++
		e.unconfirmed++
		e.paidHand += t.Paid
	}
	a := e.attendance(guest)
	if a == nil {
		a = &attendance{by: by}
		e.attendees.Set(guest.String(), a)
		addTo(&badges, guest, e.ID)
	}
	a.count++
	if by == "door" {
		a.door++
	}
	chain.Emit("Admitted", "ticket", t.ID, "guest", guest.String(), "by", by)
	return t
}

func (e *Event) unattend(guest address, door bool) {
	a := e.attendance(guest)
	if a == nil {
		return
	}
	a.count--
	if door {
		a.door--
	}
	if a.count <= 0 {
		e.attendees.Remove(guest.String())
		removeFrom(&badges, guest, e.ID)
	}
}

func (e *Event) attendance(addr address) *attendance {
	v := e.attendees.Get(addr.String())
	if v == nil {
		return nil
	}
	return v.(*attendance)
}

func (e *Event) promote() {
	for len(e.waitlist) > 0 && e.seats < e.Capacity {
		n := e.waitlist[0]
		e.waitlist = e.waitlist[1:]
		t := e.ticket(n)
		t.Status = Active
		e.seats++
		e.active++
		e.paidWaitlist -= t.Paid
		e.paidActive += t.Paid
		chain.Emit("Promoted", "ticket", t.ID)
	}
}

func (e *Event) removeFromWaitlist(n int) {
	for i, x := range e.waitlist {
		if x == n {
			e.waitlist = append(e.waitlist[:i], e.waitlist[i+1:]...)
			return
		}
	}
}

// drop burns a ticket and deletes it; its storage deposit goes back to
// whoever sent the transaction.
func (e *Event) drop(t *Ticket) {
	burn(t)
	e.tickets.Remove(key(t.Number))
	e.listed.Remove(key(t.Number))
	e.unhold(t.Holder, t.Number)
}

func (e *Event) ticket(n int) *Ticket {
	v := e.tickets.Get(key(n))
	if v == nil {
		return nil
	}
	return v.(*Ticket)
}

func (e *Event) heldBy(addr address) []int {
	v := e.held.Get(addr.String())
	if v == nil {
		return nil
	}
	return *(v.(*[]int))
}

func (e *Event) holding(addr address) int { return len(e.heldBy(addr)) }

func (e *Event) hold(addr address, n int) {
	l := append(append([]int(nil), e.heldBy(addr)...), n)
	e.held.Set(addr.String(), &l)
}

func (e *Event) unhold(addr address, n int) {
	var l []int
	for _, x := range e.heldBy(addr) {
		if x != n {
			l = append(l, x)
		}
	}
	if len(l) == 0 {
		e.held.Remove(addr.String())
		return
	}
	e.held.Set(addr.String(), &l)
}

func (t *Ticket) mustBeHeldBy(addr address) {
	if t.Holder != addr {
		panic("this is not your ticket")
	}
}

func (e *Event) unlist(t *Ticket) {
	t.Listed = false
	t.ListPrice = 0
	t.ListedAt = time.Time{}
	e.listed.Remove(key(t.Number))
}

func (e *Event) setText(title, venue, description string) {
	title = clean(title, maxTitle)
	if title == "" {
		panic("an event needs a title")
	}
	e.Title = title
	e.Venue = clean(venue, maxVenue)
	if len(description) > maxDescription {
		panic(ufmt.Sprintf("description is limited to %d bytes", maxDescription))
	}
	e.Description = strings.TrimSpace(description)
}

func (e *Event) mustBeOwner(addr address) {
	if addr != e.Owner {
		panic("only the event owner can do this")
	}
}

func (e *Event) mustBeHost(addr address) {
	if !e.IsHost(addr) {
		panic("only a host can do this")
	}
}

func (e *Event) mustBeDoorVerified(addr address) {
	a := e.attendance(addr)
	if a == nil || a.door == 0 {
		panic("only guests checked in at the door with a door code can take part")
	}
}

// sessionTime parses a session's start and keeps it inside the event.
func (e *Event) sessionTime(start string) time.Time {
	t, err := time.Parse(time.RFC3339, strings.TrimSpace(start))
	if err != nil {
		panic("start must look like 2026-12-16T18:30:00+01:00")
	}
	if t.Before(e.Start) || !t.Before(e.End) {
		panic("a session must start during the event")
	}
	return t
}

func vevent(b *strings.Builder, uid, summary, location, desc string, start, end time.Time, cancelled bool) {
	const f = "20060102T150405Z"
	b.WriteString("BEGIN:VEVENT\r\nUID:" + uid + "\r\nDTSTAMP:" + start.UTC().Format(f) +
		"\r\nDTSTART:" + start.UTC().Format(f) + "\r\nDTEND:" + end.UTC().Format(f) +
		"\r\nSUMMARY:" + icsText(summary) + "\r\n")
	if location != "" {
		b.WriteString("LOCATION:" + icsText(location) + "\r\n")
	}
	if desc != "" {
		b.WriteString("DESCRIPTION:" + icsText(desc) + "\r\n")
	}
	if cancelled {
		b.WriteString("STATUS:CANCELLED\r\n")
	}
	b.WriteString("END:VEVENT\r\n")
}

// icsText escapes text for an iCalendar value and keeps it on one line.
func icsText(s string) string {
	r := strings.NewReplacer("\\", "\\\\", ";", "\\;", ",", "\\,", "\r", "", "\n", "\\n")
	s = r.Replace(s)
	if len(s) > 900 {
		s = s[:900]
	}
	return s
}

func (e *Event) mustBeUpcoming() {
	if e.Cancelled {
		panic("the event was cancelled")
	}
	if !time.Now().Before(e.Start) {
		panic("the event has started")
	}
}

func (e *Event) mustBeLive() {
	if e.Cancelled {
		panic("the event was cancelled")
	}
	if !time.Now().Before(e.End) {
		panic("the event is over")
	}
}

// mustPay checks that exactly amount ugnot came with the call. For a paid
// call, IsUserCall and OriginSend go together: only for a direct call are the
// attached coins sure to have reached this realm.
func mustPay(cur realm, amount int64) {
	sent := unsafe.OriginSend()
	if amount == 0 {
		if len(sent) != 0 {
			panic("this is free: do not attach coins")
		}
		return
	}
	if !cur.Previous().IsUserCall() {
		panic("paying needs a direct call (gnokey maketx call or a wallet)")
	}
	if len(sent) != 1 || sent[0].Denom != denom || sent[0].Amount != amount {
		panic(ufmt.Sprintf("attach exactly %d%s", amount, denom))
	}
}

func pay(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{{denom, amount}})
}

func getEvent(id int) *Event {
	v := events.Get(key(id))
	if v == nil {
		return nil
	}
	return v.(*Event)
}

func mustEvent(id int) *Event {
	e := getEvent(id)
	if e == nil {
		panic("no event " + strconv.Itoa(id))
	}
	return e
}

// findTicket parses "<event>-<number>".
func findTicket(id string) (*Event, *Ticket) {
	a, b, ok := strings.Cut(id, "-")
	if !ok {
		return nil, nil
	}
	ev, err1 := strconv.Atoi(a)
	n, err2 := strconv.Atoi(b)
	if err1 != nil || err2 != nil {
		return nil, nil
	}
	e := getEvent(ev)
	if e == nil {
		return nil, nil
	}
	return e, e.ticket(n)
}

func mustTicket(id string) (*Event, *Ticket) {
	e, t := findTicket(id)
	if e == nil || t == nil {
		panic("no ticket " + id)
	}
	return e, t
}

func key(id int) string {
	s := strconv.Itoa(id)
	if len(s) >= 12 {
		return s
	}
	return strings.Repeat("0", 12-len(s)) + s
}

func endKey(e *Event) string {
	return key(int(e.End.Unix())) + "/" + key(e.ID)
}

func addTo(tree *avl.Tree, addr address, id int) {
	l := listOf(tree, addr)
	for _, x := range l {
		if x == id {
			return
		}
	}
	l = append(append([]int(nil), l...), id)
	tree.Set(addr.String(), &l)
}

func removeFrom(tree *avl.Tree, addr address, id int) {
	l := listOf(tree, addr)
	out := make([]int, 0, len(l))
	for _, x := range l {
		if x != id {
			out = append(out, x)
		}
	}
	tree.Set(addr.String(), &out)
}

func listOf(tree *avl.Tree, addr address) []int {
	v := tree.Get(addr.String())
	if v == nil {
		return nil
	}
	return *(v.(*[]int))
}

// clean trims s, folds it to one line and caps its length (in bytes, on a
// rune boundary). Render still sanitizes it as markdown.
func clean(s string, max int) string {
	s = strings.Join(strings.Fields(s), " ")
	if len(s) <= max {
		return s
	}
	cut := 0
	for i := range s {
		if i > max {
			break
		}
		cut = i
	}
	return s[:cut]
}

func bpsText(bps int64) string {
	whole := bps / 100
	frac := bps % 100
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + "%"
	}
	f := strconv.FormatInt(frac+100, 10)[1:]
	return strconv.FormatInt(whole, 10) + "." + strings.TrimRight(f, "0") + "%"
}
