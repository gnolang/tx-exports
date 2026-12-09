// Package doorlist runs events on gno.land: tickets, a waitlist, check-in at
// the door with a rotating QR code, and attendance badges other realms can
// read.
//
// Anyone can host an event. Guests take a ticket (free, or paid in ugnot
// held by this realm until they walk in). At the venue the host shows a door
// screen whose QR code changes every minute; scanning it opens a gnoweb
// transaction link that checks the guest in. Only someone standing at the
// door sees the current code, so a badge means the guest was there.
//
// Other realms can import this one and ask HasAttended, AttendanceCount or
// HasTicket to unlock features for people who showed up.
package doorlist

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1gly3c9dw3wsua4lh23eyth0xdtfpstzdmfk949/doorcode"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Limits keep every call's gas and storage bounded.
const (
	maxTitle       = 80
	maxVenue       = 120
	maxDescription = 2000
	maxSpeakers    = 20
	maxCoHosts     = 10
	maxCapacity    = 5000
	maxWaitlist    = 1000
	maxDuration    = 14 * 24 * 60 // minutes
	maxPrice       = 1_000_000_000_000_000
	doorEarly      = 3 * time.Hour    // a door may open this long before the start
	handEarly      = 30 * time.Minute // hosts may admit by hand this long before the start
	extraHolders   = 100              // addresses beyond capacity+waitlist that may ever hold a ticket
	denom          = "ugnot"
)

// Status of a ticket.
type Status int

const (
	Active     Status = iota // holds a seat
	Waitlisted               // waits for a seat; payment held
	Admitted                 // checked in at the door
	Returned                 // given back before the start, refunded
	Refunded                 // refunded after a cancellation or an unused waitlist spot
)

func (s Status) String() string {
	switch s {
	case Active:
		return "ticket"
	case Waitlisted:
		return "waitlist"
	case Admitted:
		return "admitted"
	case Returned:
		return "returned"
	case Refunded:
		return "refunded"
	}
	return "?"
}

// Ticket is one guest's place at one event.
type Ticket struct {
	EventID    int
	Holder     address
	Number     int // 1-based, in order of arrival
	Paid       int64
	Status     Status
	TakenAt    time.Time
	AdmittedAt time.Time
	AdmittedBy string // "door" or the admitting host's address
}

// Speaker is a talk on the programme.
type Speaker struct {
	Name string
	Talk string
	Addr address // optional
}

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
	Owner       address
	CoHosts     []address
	Speakers    []Speaker
	Cancelled   bool
	CancelNote  string
	CreatedAt   time.Time

	tickets  avl.Tree // holder address -> *Ticket
	order    []address
	waitlist []address // holders in waitlist order
	seats    int       // Active + Admitted
	admitted int
	byHand   int // admitted by a host rather than with a door code
	door     *doorcode.Door

	// ugnot accounting; the realm holds paidActive + paidWaitlist +
	// paidAdmitted - withdrawn for this event.
	paidActive   int64
	paidWaitlist int64
	paidAdmitted int64
	withdrawn    int64
}

var (
	events   avl.Tree // padded id -> *Event
	byEnd    avl.Tree // padded end unix + id -> *Event, for "coming up"
	lastID   int
	badges   avl.Tree // address -> *[]int, event ids attended
	holdings avl.Tree // address -> *[]int, event ids with a ticket
)

// ---- hosting ----

// CreateEvent publishes a new event and returns its id. start is RFC 3339
// with a UTC offset, for example 2026-12-16T18:30:00+01:00. price is in
// ugnot per ticket; 0 makes the event free.
func CreateEvent(cur realm, title, venue, start string, durationMinutes, capacity int, price int64, description string) int {
	owner := cur.Previous().Address()
	t, err := time.Parse(time.RFC3339, strings.TrimSpace(start))
	if err != nil {
		panic("start must look like 2026-12-16T18:30:00+01:00")
	}
	if !t.After(time.Now()) {
		panic("start must be in the future")
	}
	if durationMinutes < 1 || durationMinutes > maxDuration {
		panic("duration must be 1 minute to 14 days")
	}
	if capacity < 1 || capacity > maxCapacity {
		panic(ufmt.Sprintf("capacity must be 1 to %d", maxCapacity))
	}
	if price < 0 || price > maxPrice {
		panic("price out of range")
	}
	e := &Event{
		Owner:     owner,
		Start:     t,
		End:       t.Add(time.Duration(durationMinutes) * time.Minute),
		Capacity:  capacity,
		Price:     price,
		CreatedAt: time.Now(),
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

// AddSpeaker puts a talk on the programme. addr may be empty.
func AddSpeaker(cur realm, eventID int, name, talk string, addr address) {
	e := mustEvent(eventID)
	e.mustBeHost(cur.Previous().Address())
	name, talk = clean(name, 60), clean(talk, 120)
	if name == "" {
		panic("speaker needs a name")
	}
	if addr != "" && !addr.IsValid() {
		panic("invalid speaker address")
	}
	if len(e.Speakers) >= maxSpeakers {
		panic("too many speakers")
	}
	e.Speakers = append(e.Speakers, Speaker{Name: name, Talk: talk, Addr: addr})
}

// RemoveSpeaker removes the speaker at position index (1-based).
func RemoveSpeaker(cur realm, eventID, index int) {
	e := mustEvent(eventID)
	e.mustBeHost(cur.Previous().Address())
	if index < 1 || index > len(e.Speakers) {
		panic("no such speaker")
	}
	e.Speakers = append(e.Speakers[:index-1], e.Speakers[index:]...)
}

// CancelEvent calls the event off before anyone has been admitted. Every
// guest can then take their payment back with ClaimRefund.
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

// Admit checks a guest in by hand, for someone without a phone, from 30
// minutes before the start. The guest list shows who was admitted by hand.
func Admit(cur realm, eventID int, guest address) {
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
	e.admit(guest, host.String())
	e.byHand++
}

// Revoke takes back an admission before the event ends, for example when
// more people checked in than came through the door. The guest keeps the
// ticket, loses the badge, and may check in again.
func Revoke(cur realm, eventID int, guest address) {
	e := mustEvent(eventID)
	e.mustBeHost(cur.Previous().Address())
	e.mustBeLive()
	t := e.ticket(guest)
	if t == nil || t.Status != Admitted {
		panic("this guest is not admitted")
	}
	if t.AdmittedBy != "door" {
		e.byHand--
	}
	t.Status = Active
	t.AdmittedAt = time.Time{}
	t.AdmittedBy = ""
	e.admitted--
	e.paidAdmitted -= t.Paid
	e.paidActive += t.Paid
	removeFrom(&badges, guest, e.ID)
	chain.Emit("Revoked", "id", strconv.Itoa(e.ID), "guest", guest.String())
}

// Withdraw sends the owner what the event has earned, once it is over. Until
// then guests' money stays in the realm, so an owner cannot admit a few
// people early, take the money and walk away.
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

// GetTicket takes a seat, or a waitlist place when the event is full. Paid
// events need the exact price attached (-send), from a direct call.
func GetTicket(cur realm, eventID int) Status {
	e := mustEvent(eventID)
	e.mustBeUpcoming()
	holder := cur.Previous().Address()
	if t := e.ticket(holder); t != nil && (t.Status == Active || t.Status == Waitlisted || t.Status == Admitted) {
		panic("you already have a " + t.Status.String() + " for this event")
	}

	sent := unsafe.OriginSend()
	if e.Price == 0 {
		if len(sent) != 0 {
			panic("this event is free: do not attach coins")
		}
	} else {
		// IsUserCall and OriginSend go together: only for a direct call are
		// the attached coins guaranteed to have reached this realm.
		if !cur.Previous().IsUserCall() {
			panic("paid tickets need a direct call (gnokey maketx call or a wallet)")
		}
		if len(sent) != 1 || sent[0].Denom != denom || sent[0].Amount != e.Price {
			panic(ufmt.Sprintf("attach exactly %d%s", e.Price, denom))
		}
	}

	status := Active
	if e.seats >= e.Capacity {
		if len(e.waitlist) >= maxWaitlist {
			panic("sold out and the waitlist is full")
		}
		status = Waitlisted
	}
	t := &Ticket{
		EventID: e.ID,
		Holder:  holder,
		Number:  len(e.order) + 1,
		Paid:    e.Price,
		Status:  status,
		TakenAt: time.Now(),
	}
	if e.ticket(holder) == nil {
		if len(e.order) >= e.Capacity+maxWaitlist+extraHolders {
			panic("too many people have held tickets for this event")
		}
		e.order = append(e.order, holder)
		addTo(&holdings, holder, e.ID)
	} else {
		t.Number = e.ticket(holder).Number // coming back after a return
	}
	e.tickets.Set(holder.String(), t)
	if status == Active {
		e.seats++
		e.paidActive += t.Paid
	} else {
		e.waitlist = append(e.waitlist, holder)
		e.paidWaitlist += t.Paid
	}
	chain.Emit("Ticket", "id", strconv.Itoa(e.ID), "holder", holder.String(), "status", status.String())
	return status
}

// ReturnTicket gives a seat or waitlist place back before the start, with a
// full refund. The first person on the waitlist takes the freed seat.
func ReturnTicket(cur realm, eventID int) {
	e := mustEvent(eventID)
	e.mustBeUpcoming()
	holder := cur.Previous().Address()
	t := e.ticket(holder)
	if t == nil || (t.Status != Active && t.Status != Waitlisted) {
		panic("no ticket to return")
	}
	if t.Status == Active {
		e.seats--
		e.paidActive -= t.Paid
		e.promote()
	} else {
		e.removeFromWaitlist(holder)
		e.paidWaitlist -= t.Paid
	}
	t.Status = Returned
	if t.Paid > 0 {
		pay(cur, holder, t.Paid)
	}
}

// ClaimRefund pays back a ticket of a cancelled event, or a waitlist place
// that never became a seat once the event has started.
func ClaimRefund(cur realm, eventID int) int64 {
	e := mustEvent(eventID)
	holder := cur.Previous().Address()
	t := e.ticket(holder)
	if t == nil {
		panic("no ticket")
	}
	switch {
	case e.Cancelled && t.Status == Active:
		e.paidActive -= t.Paid
		e.seats--
	case (e.Cancelled || !time.Now().Before(e.Start)) && t.Status == Waitlisted:
		e.removeFromWaitlist(holder)
		e.paidWaitlist -= t.Paid
	default:
		panic("nothing to refund")
	}
	t.Status = Refunded
	if t.Paid > 0 {
		pay(cur, holder, t.Paid)
	}
	return t.Paid
}

// CheckIn admits the caller with the code from the door screen. The door
// screen's QR code is a gnoweb link to this function with the code filled in.
func CheckIn(cur realm, eventID int, code string) int {
	guest := cur.Previous().Address()
	e := mustEvent(eventID)
	e.mustBeLive()
	if e.door == nil {
		panic("the door is not open")
	}
	t := e.ticket(guest)
	if t == nil || t.Status != Active {
		if t != nil && t.Status == Admitted {
			panic("you are already in")
		}
		panic("you need a ticket for this event")
	}
	if _, err := e.door.Check(strings.ToLower(strings.TrimSpace(code)), time.Now()); err != nil {
		panic(err.Error())
	}
	e.admit(guest, "door")
	return t.Number
}

// ---- reading, for Render and for other realms ----

// HasAttended reports whether addr was admitted to the event.
func HasAttended(eventID int, addr address) bool {
	e := getEvent(eventID)
	if e == nil {
		return false
	}
	t := e.ticket(addr)
	return t != nil && t.Status == Admitted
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

// AdmittedBy says how addr got in: "door" for a door code, the host's
// address for a hand admission, "" if not admitted.
func AdmittedBy(eventID int, addr address) string {
	e := getEvent(eventID)
	if e == nil {
		return ""
	}
	t := e.ticket(addr)
	if t == nil || t.Status != Admitted {
		return ""
	}
	return t.AdmittedBy
}

// EventOwner returns the owner of an event, or "" for an unknown id.
func EventOwner(eventID int) address {
	e := getEvent(eventID)
	if e == nil {
		return ""
	}
	return e.Owner
}

// EventsAttended lists the ids of events addr has been admitted to, oldest first.
func EventsAttended(addr address) []int {
	return append([]int(nil), listOf(&badges, addr)...)
}

// HasTicket reports whether addr holds a seat (admitted or not).
func HasTicket(eventID int, addr address) bool {
	e := getEvent(eventID)
	if e == nil {
		return false
	}
	t := e.ticket(addr)
	return t != nil && (t.Status == Active || t.Status == Admitted)
}

// IsHost reports whether addr owns or co-hosts the event.
func IsHost(eventID int, addr address) bool {
	e := getEvent(eventID)
	return e != nil && e.IsHost(addr)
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
	return e.paidAdmitted + e.paidActive - e.withdrawn
}

// ---- internals ----

func (e *Event) admit(guest address, by string) {
	t := e.ticket(guest)
	if t == nil {
		panic("no ticket for this guest")
	}
	if t.Status == Admitted {
		panic("already admitted")
	}
	if t.Status != Active {
		panic("ticket is " + t.Status.String())
	}
	t.Status = Admitted
	t.AdmittedAt = time.Now()
	t.AdmittedBy = by
	e.admitted++
	e.paidActive -= t.Paid
	e.paidAdmitted += t.Paid
	addTo(&badges, guest, e.ID)
	chain.Emit("Admitted", "id", strconv.Itoa(e.ID), "guest", guest.String(), "by", by)
}

func (e *Event) promote() {
	for len(e.waitlist) > 0 && e.seats < e.Capacity {
		next := e.waitlist[0]
		e.waitlist = e.waitlist[1:]
		t := e.ticket(next)
		t.Status = Active
		e.seats++
		e.paidWaitlist -= t.Paid
		e.paidActive += t.Paid
		chain.Emit("Promoted", "id", strconv.Itoa(e.ID), "holder", next.String())
	}
}

func (e *Event) removeFromWaitlist(holder address) {
	for i, a := range e.waitlist {
		if a == holder {
			e.waitlist = append(e.waitlist[:i], e.waitlist[i+1:]...)
			return
		}
	}
}

func (e *Event) ticket(holder address) *Ticket {
	v := e.tickets.Get(holder.String())
	if v == nil {
		return nil
	}
	return v.(*Ticket)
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

func key(id int) string {
	s := strconv.Itoa(id)
	return strings.Repeat("0", 10-len(s)) + s
}

func addTo(tree *avl.Tree, addr address, id int) {
	l := listOf(tree, addr)
	for _, x := range l {
		if x == id {
			return
		}
	}
	l = append(l, id)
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

func endKey(e *Event) string {
	return key(int(e.End.Unix())) + "/" + key(e.ID)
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
