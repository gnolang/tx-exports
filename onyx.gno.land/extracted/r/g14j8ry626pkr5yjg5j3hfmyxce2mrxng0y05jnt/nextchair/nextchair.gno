// Package nextchair is a walk-in queue board for barbershops, nail salons,
// and other small shops where customers still ask "how many people ahead of me?"
//
// A shop owner creates a queue. Customers join with a nickname and a service,
// see their position and an estimated wait on the public board, and can leave
// at any time. The owner calls the next customer, then marks the visit as
// completed or a no-show. One address can hold only one active ticket per
// shop, which keeps the board honest without collecting phone numbers.
package nextchair

import (
	"strconv"
	"strings"

	"chain"
)

const (
	maxNameLen     = 48
	maxNicknameLen = 24
	maxServiceLen  = 40
	maxCapacity    = 50
	minAvgMinutes  = 5
	maxAvgMinutes  = 180
)

type ticketStatus int

const (
	statusWaiting ticketStatus = iota
	statusCalled
	statusDone
	statusNoShow
	statusLeft
)

type ticket struct {
	number   int
	customer address
	nickname string
	service  string
	status   ticketStatus
}

type shop struct {
	id         int
	owner      address
	name       string
	service    string
	capacity   int
	avgMinutes int
	open       bool
	nextNumber int
	served     int
	noShows    int
	tickets    []*ticket
}

var (
	shops       []*shop
	activeByKey = map[string]*ticket{}
)

// CreateShop opens a new queue and returns its shop ID.
func CreateShop(cur realm, name, service string, capacity, avgMinutes int) int {
	owner := caller(cur)
	name = clean(name, maxNameLen, "shop name")
	service = clean(service, maxServiceLen, "service")
	if capacity < 1 || capacity > maxCapacity {
		panic("capacity must be between 1 and 50")
	}
	if avgMinutes < minAvgMinutes || avgMinutes > maxAvgMinutes {
		panic("average minutes must be between 5 and 180")
	}
	s := &shop{
		id:         len(shops) + 1,
		owner:      owner,
		name:       name,
		service:    service,
		capacity:   capacity,
		avgMinutes: avgMinutes,
		open:       true,
		nextNumber: 1,
	}
	shops = append(shops, s)
	chain.Emit("ShopCreated", "shop", strconv.Itoa(s.id), "name", s.name)
	return s.id
}

// SetOpen lets the owner pause or resume new tickets. Existing tickets stay.
func SetOpen(cur realm, shopID int, open bool) {
	s := mustShop(shopID)
	mustOwner(cur, s)
	s.open = open
	chain.Emit("ShopOpenChanged", "shop", strconv.Itoa(s.id), "open", strconv.FormatBool(open))
}

// Join takes a ticket and returns its number.
func Join(cur realm, shopID int, nickname, service string) int {
	customer := caller(cur)
	s := mustShop(shopID)
	if !s.open {
		panic("queue is closed")
	}
	nickname = clean(nickname, maxNicknameLen, "nickname")
	service = clean(service, maxServiceLen, "service")
	key := activeKey(s.id, customer)
	if activeByKey[key] != nil {
		panic("you already have an active ticket in this shop")
	}
	if activeCount(s) >= s.capacity {
		panic("queue is full")
	}
	t := &ticket{
		number:   s.nextNumber,
		customer: customer,
		nickname: nickname,
		service:  service,
		status:   statusWaiting,
	}
	s.nextNumber++
	s.tickets = append(s.tickets, t)
	activeByKey[key] = t
	chain.Emit("TicketJoined", "shop", strconv.Itoa(s.id), "ticket", strconv.Itoa(t.number))
	return t.number
}

// Leave cancels the caller's active ticket.
func Leave(cur realm, shopID int) {
	customer := caller(cur)
	s := mustShop(shopID)
	t := activeByKey[activeKey(s.id, customer)]
	if t == nil {
		panic("no active ticket")
	}
	finish(s, t, statusLeft)
	chain.Emit("TicketLeft", "shop", strconv.Itoa(s.id), "ticket", strconv.Itoa(t.number))
}

// CallNext moves the first waiting ticket to "called" and returns its number.
// It returns 0 when nobody is waiting. Only one ticket can be called at once.
func CallNext(cur realm, shopID int) int {
	s := mustShop(shopID)
	mustOwner(cur, s)
	if calledTicket(s) != nil {
		panic("finish the called ticket first")
	}
	for _, t := range s.tickets {
		if t.status == statusWaiting {
			t.status = statusCalled
			chain.Emit("TicketCalled", "shop", strconv.Itoa(s.id), "ticket", strconv.Itoa(t.number))
			return t.number
		}
	}
	return 0
}

// Complete marks the called ticket as served.
func Complete(cur realm, shopID int) int {
	s := mustShop(shopID)
	mustOwner(cur, s)
	t := calledTicket(s)
	if t == nil {
		panic("no called ticket")
	}
	finish(s, t, statusDone)
	s.served++
	chain.Emit("TicketCompleted", "shop", strconv.Itoa(s.id), "ticket", strconv.Itoa(t.number))
	return t.number
}

// NoShow marks the called ticket as a no-show and frees the chair.
func NoShow(cur realm, shopID int) int {
	s := mustShop(shopID)
	mustOwner(cur, s)
	t := calledTicket(s)
	if t == nil {
		panic("no called ticket")
	}
	finish(s, t, statusNoShow)
	s.noShows++
	chain.Emit("TicketNoShow", "shop", strconv.Itoa(s.id), "ticket", strconv.Itoa(t.number))
	return t.number
}

// QueueLength returns waiting plus called tickets for a shop.
func QueueLength(shopID int) int {
	return activeCount(mustShop(shopID))
}

// Position returns the caller's 1-based place among active tickets, or 0.
// A called ticket is position 1.
func Position(shopID int, customer address) int {
	s := mustShop(shopID)
	pos := 0
	// Called first, then waiting in ticket order.
	for _, wanted := range []ticketStatus{statusCalled, statusWaiting} {
		for _, t := range s.tickets {
			if t.status != wanted {
				continue
			}
			pos++
			if t.customer == customer {
				return pos
			}
		}
	}
	return 0
}

// EstimatedWaitMinutes estimates the wait for a new ticket joining now.
func EstimatedWaitMinutes(shopID int) int {
	s := mustShop(shopID)
	return activeCount(s) * s.avgMinutes
}

// ShopCount returns how many queues exist.
func ShopCount() int {
	return len(shops)
}

// Render shows the public queue board.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# NextChair\n\n")
	b.WriteString("A public walk-in queue for barbershops and nail salons. ")
	b.WriteString("Join with a nickname, watch your place, and leave anytime — no phone number needed.\n\n")
	if len(shops) == 0 {
		b.WriteString("No shops yet. A shop owner can create the first queue with `CreateShop`.\n")
		return b.String()
	}
	for _, s := range shops {
		state := "open"
		if !s.open {
			state = "closed"
		}
		b.WriteString("## #" + strconv.Itoa(s.id) + " " + escape(s.name) + "\n\n")
		b.WriteString("- Service: " + escape(s.service) + "\n")
		b.WriteString("- Queue: " + state + ", " + strconv.Itoa(activeCount(s)) + "/" + strconv.Itoa(s.capacity) + " active\n")
		b.WriteString("- Estimated wait for a new ticket: " + strconv.Itoa(EstimatedWaitMinutes(s.id)) + " min\n")
		b.WriteString("- Served: " + strconv.Itoa(s.served) + " · No-shows: " + strconv.Itoa(s.noShows) + "\n\n")
		called := calledTicket(s)
		if called != nil {
			b.WriteString("**Now called:** #" + strconv.Itoa(called.number) + " " + escape(called.nickname) +
				" (" + escape(called.service) + ")\n\n")
		}
		pos := 0
		for _, t := range s.tickets {
			if t.status != statusWaiting {
				continue
			}
			pos++
			b.WriteString(strconv.Itoa(pos) + ". #" + strconv.Itoa(t.number) + " " + escape(t.nickname) +
				" — " + escape(t.service) + " · about " + strconv.Itoa(pos*s.avgMinutes) + " min\n")
		}
		if pos == 0 && called == nil {
			b.WriteString("Nobody is waiting. Walk-ins welcome.\n")
		}
		b.WriteString("\n")
	}
	return b.String()
}

func caller(cur realm) address {
	if !cur.Previous().IsUserCall() {
		panic("direct user call required")
	}
	return cur.Previous().Address()
}

func mustShop(shopID int) *shop {
	if shopID < 1 || shopID > len(shops) {
		panic("shop not found")
	}
	return shops[shopID-1]
}

func mustOwner(cur realm, s *shop) {
	if caller(cur) != s.owner {
		panic("only the shop owner can do that")
	}
}

func activeKey(shopID int, customer address) string {
	return strconv.Itoa(shopID) + ":" + customer.String()
}

func activeCount(s *shop) int {
	n := 0
	for _, t := range s.tickets {
		if t.status == statusWaiting || t.status == statusCalled {
			n++
		}
	}
	return n
}

func calledTicket(s *shop) *ticket {
	for _, t := range s.tickets {
		if t.status == statusCalled {
			return t
		}
	}
	return nil
}

func finish(s *shop, t *ticket, status ticketStatus) {
	t.status = status
	delete(activeByKey, activeKey(s.id, t.customer))
}

func clean(value string, maxLen int, label string) string {
	value = strings.TrimSpace(value)
	if value == "" {
		panic(label + " is required")
	}
	if len(value) > maxLen {
		panic(label + " is too long")
	}
	if strings.ContainsAny(value, "\n\r") {
		panic(label + " must be one line")
	}
	return value
}

func escape(value string) string {
	r := strings.NewReplacer("\\", "\\\\", "|", "\\|", "<", "&lt;", ">", "&gt;", "#", "\\#", "*", "\\*", "_", "\\_", "`", "\\`")
	return r.Replace(value)
}
