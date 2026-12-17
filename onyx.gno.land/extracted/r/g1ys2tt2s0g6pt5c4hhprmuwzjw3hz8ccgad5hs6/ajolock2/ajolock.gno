// Package ajolock is a rotating savings circle where the payout order
// freezes at start and the pot can only move to the member whose turn
// it is. The organizer holds nothing and cannot reorder, divert, or
// release early.
package ajolock

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

const (
	stateOpen      = "open"
	stateStarted   = "started"
	stateFinished  = "finished"
	stateCancelled = "cancelled"

	// Bounds keep every multiplication far from int64 overflow:
	// pot is at most 50 * maxContribution, paid totals are smaller.
	maxContribution = int64(1000000000000000)
	maxWindowBlocks = int64(10000000)
	maxRenderList   = 20
)

type Circle struct {
	ID           int
	Name         string
	Organizer    address
	Contribution int64 // ugnot per member per round
	Seats        int
	WindowBlocks int64 // blocks allowed per round before refunds open
	State        string
	Members      []address // join order, frozen once started
	PaidThisTurn []bool
	PaidTotal    []int64
	Received     []bool
	Turn         int   // index into Members, the only allowed recipient
	Held         int64 // ugnot held for the current round
	RoundStart   int64 // chain height when the current round opened
	Released     int64 // total ugnot released across all rounds
}

var (
	circles []*Circle
	nextID  int
)

func get(id int) *Circle {
	if id < 0 || id >= len(circles) {
		panic("circle not found")
	}
	return circles[id]
}

func memberIndex(c *Circle, who address) int {
	for i, m := range c.Members {
		if m == who {
			return i
		}
	}
	return -1
}

// Coins attached to a call that is not a contribution would sit in
// the realm with no circle accounting for them. Refuse them so funds
// cannot be trapped by a mistaken or hostile attached send. A direct
// bank send to the realm address cannot be refused by any realm, and
// such coins are not counted in any circle Held amount.
func assertNoSend() {
	if len(unsafe.OriginSend()) != 0 {
		panic("do not attach coins to this call")
	}
}

// CreateCircle opens a circle. The creator takes the first seat.
// Contribution is in ugnot. WindowBlocks is the per round deadline in
// blocks, after which an incomplete round can be refunded.
func CreateCircle(cur realm, name string, contribution int64, seats int, windowBlocks int64) int {
	runtime.AssertOriginCall()
	assertNoSend()
	return createCircle(unsafe.OriginCaller(), name, contribution, seats, windowBlocks)
}

func createCircle(organizer address, name string, contribution int64, seats int, windowBlocks int64) int {
	name = strings.TrimSpace(name)
	if name == "" || len(name) > 60 {
		panic("name must be 1 to 60 characters")
	}
	if strings.ContainsAny(name, "\n\r\t#[]()<>`\\|*_") {
		panic("name contains characters that are not allowed")
	}
	if contribution <= 0 || contribution > maxContribution {
		panic("contribution must be positive and within the safe bound")
	}
	if seats < 2 || seats > 50 {
		panic("seats must be between 2 and 50")
	}
	if windowBlocks < 10 || windowBlocks > maxWindowBlocks {
		panic("window must be between 10 and 10000000 blocks")
	}
	c := &Circle{
		ID:           nextID,
		Name:         name,
		Organizer:    organizer,
		Contribution: contribution,
		Seats:        seats,
		WindowBlocks: windowBlocks,
		State:        stateOpen,
		Members:      []address{organizer},
		PaidThisTurn: []bool{false},
		PaidTotal:    []int64{0},
		Received:     []bool{false},
	}
	circles = append(circles, c)
	nextID++
	return c.ID
}

// Join takes the next seat. Seat order is payout order.
func Join(cur realm, id int) int {
	runtime.AssertOriginCall()
	assertNoSend()
	return join(unsafe.OriginCaller(), id)
}

func join(who address, id int) int {
	c := get(id)
	if c.State != stateOpen {
		panic("circle is not open for joining, order is frozen")
	}
	if memberIndex(c, who) >= 0 {
		panic("already a member")
	}
	if len(c.Members) >= c.Seats {
		panic("circle is full")
	}
	c.Members = append(c.Members, who)
	c.PaidThisTurn = append(c.PaidThisTurn, false)
	c.PaidTotal = append(c.PaidTotal, 0)
	c.Received = append(c.Received, false)
	return len(c.Members) - 1
}

// LeaveBeforeStart lets a non-organizer member leave an open circle.
// No contributions exist before start, so nothing is owed. After
// start there is no leave, which is what freezes the order.
func LeaveBeforeStart(cur realm, id int) {
	runtime.AssertOriginCall()
	assertNoSend()
	leaveBeforeStart(unsafe.OriginCaller(), id)
}

func leaveBeforeStart(who address, id int) {
	c := get(id)
	if c.State != stateOpen {
		panic("circle is not open, order is frozen")
	}
	if who == c.Organizer {
		panic("organizer must cancel the circle instead of leaving")
	}
	idx := memberIndex(c, who)
	if idx < 0 {
		panic("only members can leave")
	}
	c.Members = append(c.Members[:idx], c.Members[idx+1:]...)
	c.PaidThisTurn = append(c.PaidThisTurn[:idx], c.PaidThisTurn[idx+1:]...)
	c.PaidTotal = append(c.PaidTotal[:idx], c.PaidTotal[idx+1:]...)
	c.Received = append(c.Received[:idx], c.Received[idx+1:]...)
}

// Start freezes the payout order. After this, nobody can join, leave,
// or reorder. Only the organizer can start, and only when full, so
// every seat in the frozen order is a real member.
func Start(cur realm, id int) {
	runtime.AssertOriginCall()
	assertNoSend()
	start(unsafe.OriginCaller(), id)
}

func start(who address, id int) {
	c := get(id)
	if who != c.Organizer {
		panic("only the organizer can start")
	}
	if c.State != stateOpen {
		panic("circle already started or closed")
	}
	if len(c.Members) != c.Seats {
		panic("circle is not full yet")
	}
	c.State = stateStarted
	c.Turn = 0
	c.RoundStart = runtime.ChainHeight()
}

// CancelBeforeStart closes an open circle. No contributions are taken
// before start, so there is nothing to refund.
func CancelBeforeStart(cur realm, id int) {
	runtime.AssertOriginCall()
	assertNoSend()
	assertNoSend()
	cancelBeforeStart(unsafe.OriginCaller(), id)
}

func cancelBeforeStart(who address, id int) {
	c := get(id)
	if who != c.Organizer {
		panic("only the organizer can cancel before start")
	}
	if c.State != stateOpen {
		panic("only an open circle can be cancelled this way")
	}
	c.State = stateCancelled
}

// Contribute pays exactly one contribution for the current round.
// Send the coins with the transaction. Wrong amounts are refused.
func Contribute(cur realm, id int) {
	runtime.AssertOriginCall()
	contribute(unsafe.OriginCaller(), id, unsafe.OriginSend())
}

func contribute(who address, id int, sent chain.Coins) {
	c := get(id)
	if c.State != stateStarted {
		panic("circle is not running")
	}
	idx := memberIndex(c, who)
	if idx < 0 {
		panic("only members can contribute")
	}
	if c.PaidThisTurn[idx] {
		panic("already paid this round")
	}
	if runtime.ChainHeight() > c.RoundStart+c.WindowBlocks {
		panic("round deadline has passed, refund the stuck round instead")
	}
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount != c.Contribution {
		panic("send exactly the contribution in ugnot")
	}
	c.PaidThisTurn[idx] = true
	c.PaidTotal[idx] += c.Contribution
	c.Held += c.Contribution
}

// Release sends the full pot to the member whose turn it is. There is
// no recipient parameter to abuse. Anyone may call it once every
// member has paid this round, and it cannot run twice for one round
// because the turn advances and the held pot resets to zero.
func Release(cur realm, id int) address {
	runtime.AssertOriginCall()
	assertNoSend()
	return release(cur, id)
}

func release(cur realm, id int) address {
	c := get(id)
	if c.State != stateStarted {
		panic("circle is not running")
	}
	pot := c.Contribution * int64(c.Seats)
	if c.Held != pot {
		panic("pot is not full yet, release refused")
	}
	for i := range c.Members {
		if !c.PaidThisTurn[i] {
			panic("a member has not paid this round, release refused")
		}
	}
	recipient := c.Members[c.Turn]
	// Effects before the coin send, so state is already advanced if
	// the send path is ever re-entered. A failed send panics and the
	// whole transaction rolls back.
	c.Received[c.Turn] = true
	c.Released += pot
	c.Held = 0
	for i := range c.PaidThisTurn {
		c.PaidThisTurn[i] = false
	}
	c.Turn++
	c.RoundStart = runtime.ChainHeight()
	if c.Turn >= c.Seats {
		c.State = stateFinished
	}
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(cur.Address(), recipient, chain.Coins{{Denom: "ugnot", Amount: pot}})
	return recipient
}

// RefundStuckRound is the exit when a round misses its deadline with
// an incomplete pot. Every member who paid this round gets their
// contribution back, and the circle closes. Past rounds already paid
// out stay paid. Nobody, including the organizer, can take the pot.
func RefundStuckRound(cur realm, id int) {
	runtime.AssertOriginCall()
	assertNoSend()
	refundStuckRound(cur, unsafe.OriginCaller(), id)
}

func refundStuckRound(cur realm, who address, id int) {
	c := get(id)
	if c.State != stateStarted {
		panic("circle is not running")
	}
	if memberIndex(c, who) < 0 {
		panic("only members can trigger a refund")
	}
	if c.Held >= c.Contribution*int64(c.Seats) {
		panic("pot is full, release it instead")
	}
	if runtime.ChainHeight() <= c.RoundStart+c.WindowBlocks {
		panic("round deadline has not passed yet")
	}
	type refund struct {
		to     address
		amount int64
	}
	var refunds []refund
	for i, m := range c.Members {
		if c.PaidThisTurn[i] {
			refunds = append(refunds, refund{to: m, amount: c.Contribution})
			c.PaidThisTurn[i] = false
			c.PaidTotal[i] -= c.Contribution
		}
	}
	c.Held = 0
	c.State = stateCancelled
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	for _, r := range refunds {
		banker_.SendCoins(cur.Address(), r.to, chain.Coins{{Denom: "ugnot", Amount: r.amount}})
	}
}

// CircleCount returns how many circles exist.
func CircleCount() int {
	return len(circles)
}

// TotalHeld returns the sum of every circle Held amount. The realm
// coin balance should equal this plus any coins sent directly to the
// realm address outside a contribution, which no realm can refuse
// and which belong to no circle.
func TotalHeld() int64 {
	var total int64
	for _, c := range circles {
		total += c.Held
	}
	return total
}

func short(a address) string {
	s := a.String()
	if len(s) > 14 {
		return s[:8] + "..." + s[len(s)-4:]
	}
	return s
}

func renderCircle(c *Circle) string {
	var b strings.Builder
	b.WriteString("## Circle " + strconv.Itoa(c.ID) + ": " + c.Name + "\n\n")
	b.WriteString("- State: **" + c.State + "**\n")
	b.WriteString("- Contribution: " + strconv.FormatInt(c.Contribution, 10) + " ugnot per member per round\n")
	b.WriteString("- Seats: " + strconv.Itoa(len(c.Members)) + " of " + strconv.Itoa(c.Seats) + " filled\n")
	b.WriteString("- Pot held now: " + strconv.FormatInt(c.Held, 10) + " ugnot\n")
	b.WriteString("- Total released: " + strconv.FormatInt(c.Released, 10) + " ugnot\n")
	if c.State == stateStarted {
		b.WriteString("- Next payout goes to seat " + strconv.Itoa(c.Turn) + " only: `" + c.Members[c.Turn].String() + "`\n")
		b.WriteString("- Round deadline height: " + strconv.FormatInt(c.RoundStart+c.WindowBlocks, 10) + "\n")
	}
	b.WriteString("\n| Seat | Member | Paid this round | Paid total (ugnot) | Received pot |\n")
	b.WriteString("| --- | --- | --- | --- | --- |\n")
	for i, m := range c.Members {
		paid := "no, missed so far"
		if c.PaidThisTurn[i] {
			paid = "yes"
		}
		if c.State != stateStarted {
			paid = "-"
		}
		recv := "no"
		if c.Received[i] {
			recv = "yes"
		}
		b.WriteString("| " + strconv.Itoa(i) + " | `" + short(m) + "` | " + paid + " | " + strconv.FormatInt(c.PaidTotal[i], 10) + " | " + recv + " |\n")
	}
	b.WriteString("\nThe payout order above froze when the circle started. There is no reorder, withdraw, or redirect function in this realm.\n")
	return b.String()
}

// Render is the gnoweb page. Empty path lists circles, a numeric path
// shows one circle.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Ajo Lock\n\n")
	b.WriteString("In a rotating savings circle, the person holding the pot can delay it, divert it, or rewrite who gets paid next. Ajo Lock freezes the payout order at start, holds each round in the realm, and releases only to the member whose turn it is.\n\n")
	if path != "" {
		id, err := strconv.Atoi(path)
		if err != nil || id < 0 || id >= len(circles) {
			return b.String() + "Circle not found.\n"
		}
		return b.String() + renderCircle(circles[id])
	}
	if len(circles) == 0 {
		b.WriteString("No circles yet. Create one with CreateCircle.\n")
		return b.String()
	}
	start := 0
	if len(circles) > maxRenderList {
		start = len(circles) - maxRenderList
		b.WriteString("Showing the latest " + strconv.Itoa(maxRenderList) + " of " + strconv.Itoa(len(circles)) + " circles. Open a numeric path for a specific circle.\n\n")
	}
	for _, c := range circles[start:] {
		b.WriteString(renderCircle(c))
		b.WriteString("\n---\n\n")
	}
	return b.String()
}
