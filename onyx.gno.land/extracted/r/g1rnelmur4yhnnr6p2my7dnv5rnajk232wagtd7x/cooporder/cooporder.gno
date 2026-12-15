// Package cooporder is Co-op Order Book: group-purchase escrow for a
// cooperative pooling member money for one bulk order from one supplier.
//
// The pool is held by this realm. A deposit share goes to the supplier
// only after the funding target is met. The balance goes to the supplier
// only after a quorum of paying members confirms delivery. If the
// deadline height passes before the target is met, every member can
// pull their own contribution back. Nobody, including the organiser,
// can move pooled money any other way.
//
// Money rules, following the Gno security pattern used by live Onyx
// realms: payable entry points require a direct user call
// (cur.Previous().IsUserCall()) before reading unsafe.OriginSend(), so
// the attached coins are guaranteed to have landed at this realm.
// Non-payable entry points reject attached coins so nothing is stranded.
// State changes happen before any banker send.
package cooporder

import (
	"strconv"
	"strings"

	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
)

const denom = "ugnot"

// Order states.
const (
	StateOpen      = "open"
	StateFunded    = "funded"
	StateDelivered = "delivered"
	StateExpired   = "expired"
)

type order struct {
	id             int
	organiser      address
	supplier       address
	title          string
	item           string
	target         int64 // ugnot
	depositPct     int64 // 1..90
	deadlineHeight int64
	state          string
	raised         int64
	released       int64
	members        []address
	paid           map[address]int64
	refunded       map[address]bool
	votes          map[address]bool
	voteCount      int
}

var (
	orders []*order
	nextID = 1
)

// payout is a coin movement decided by the pure logic layer and executed
// by the crossing wrapper, so tests can assert money movement without a
// banker.
type payout struct {
	to     address
	amount int64
}

// ---------- pure logic (no chain reads, fully testable) ----------

func cleanText(raw string, max int) string {
	s := strings.TrimSpace(raw)
	if len(s) == 0 || len(s) > max {
		panic("text empty or too long")
	}
	for _, r := range s {
		if r == '#' || r == '*' || r == '`' || r == '[' || r == ']' || r == '<' || r == '>' || r == '\n' {
			panic("text contains a character Render cannot print safely")
		}
	}
	return s
}

func createOrder(organiser, supplier address, title, item string, target, depositPct, deadlineHeight int64) int {
	if supplier == organiser {
		panic("supplier cannot be the organiser")
	}
	if target <= 0 {
		panic("target must be positive")
	}
	if depositPct < 1 || depositPct > 90 {
		panic("deposit percent must be 1 to 90")
	}
	o := &order{
		id:             nextID,
		organiser:      organiser,
		supplier:       supplier,
		title:          cleanText(title, 80),
		item:           cleanText(item, 120),
		target:         target,
		depositPct:     depositPct,
		deadlineHeight: deadlineHeight,
		state:          StateOpen,
		paid:           make(map[address]int64),
		refunded:       make(map[address]bool),
		votes:          make(map[address]bool),
	}
	nextID++
	orders = append(orders, o)
	return o.id
}

func mustOrder(id int) *order {
	for _, o := range orders {
		if o.id == id {
			return o
		}
	}
	panic("no such order")
}

func contribute(o *order, caller address, amount, height int64) {
	if o.state != StateOpen {
		panic("order is not open for contributions")
	}
	if height > o.deadlineHeight {
		panic("deadline passed, contributions closed")
	}
	if amount <= 0 {
		panic("contribution must be positive")
	}
	if o.raised+amount > o.target {
		panic("contribution would pass the target, send only the shortfall")
	}
	if o.paid[caller] == 0 {
		o.members = append(o.members, caller)
	}
	o.paid[caller] += amount
	o.raised += amount
	if o.raised == o.target {
		o.state = StateFunded
	}
}

func releaseDeposit(o *order, caller address) payout {
	if caller != o.organiser {
		panic("only the organiser releases the deposit")
	}
	if o.state != StateFunded {
		panic("deposit releases only once the target is met")
	}
	if o.released != 0 {
		panic("deposit already released")
	}
	amount := o.target * o.depositPct / 100
	o.released = amount
	return payout{to: o.supplier, amount: amount}
}

func confirmDelivery(o *order, caller address) (payout, bool) {
	if o.state != StateFunded {
		panic("delivery can be confirmed only on a funded order")
	}
	if o.released == 0 {
		panic("deposit not released yet")
	}
	if o.paid[caller] == 0 {
		panic("only paying members confirm delivery")
	}
	if o.votes[caller] {
		panic("already voted")
	}
	o.votes[caller] = true
	o.voteCount++
	// Quorum: strictly more than half of paying members.
	if o.voteCount*2 <= len(o.members) {
		return payout{}, false
	}
	amount := o.target - o.released
	o.released = o.target
	o.state = StateDelivered
	return payout{to: o.supplier, amount: amount}, true
}

func refund(o *order, caller address, height int64) payout {
	if o.state == StateOpen && height > o.deadlineHeight {
		o.state = StateExpired
	}
	if o.state != StateExpired {
		panic("refunds open only after the deadline passes short of target")
	}
	amount := o.paid[caller]
	if amount == 0 {
		panic("caller paid nothing into this order")
	}
	if o.refunded[caller] {
		panic("already refunded")
	}
	o.refunded[caller] = true
	return payout{to: caller, amount: amount}
}

// ---------- crossing wrappers (the on-chain entry points) ----------

func mustNoCoins() {
	if len(unsafe.OriginSend()) != 0 {
		panic("do not attach coins to this call")
	}
}

func send(cur realm, p payout) {
	if p.amount <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), p.to, chain.NewCoins(chain.NewCoin(denom, p.amount)))
}

// CreateOrder opens a group order. deadlineBlocks is counted from the
// current chain height.
func CreateOrder(cur realm, title, item string, supplier address, targetUgnot, depositPct, deadlineBlocks int64) int {
	mustNoCoins()
	if deadlineBlocks <= 0 {
		panic("deadline must be in the future")
	}
	caller := cur.Previous().Address()
	return createOrder(caller, supplier, title, item, targetUgnot, depositPct, runtime.ChainHeight()+deadlineBlocks)
}

// Contribute pays into an open order. Attach exactly the ugnot amount
// with -send; overpaying past the target is refused.
func Contribute(cur realm, id int) {
	if !cur.Previous().IsUserCall() {
		panic("contributions must come from a direct user call")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent.AmountOf(denom) <= 0 {
		panic("attach exactly one ugnot amount with -send")
	}
	contribute(mustOrder(id), cur.Previous().Address(), sent.AmountOf(denom), runtime.ChainHeight())
}

// ReleaseDeposit sends the deposit share to the supplier. Organiser
// only, funded orders only, once.
func ReleaseDeposit(cur realm, id int) {
	mustNoCoins()
	send(cur, releaseDeposit(mustOrder(id), cur.Previous().Address()))
}

// ConfirmDelivery records a paying member's delivery vote. On quorum
// the remaining balance is released to the supplier in the same call.
func ConfirmDelivery(cur realm, id int) {
	mustNoCoins()
	p, done := confirmDelivery(mustOrder(id), cur.Previous().Address())
	if done {
		send(cur, p)
	}
}

// Refund returns the caller's own contribution after an order expires
// short of target.
func Refund(cur realm, id int) {
	mustNoCoins()
	send(cur, refund(mustOrder(id), cur.Previous().Address(), runtime.ChainHeight()))
}

// ---------- Render (the gnoweb page) ----------

func gnot(ugnot int64) string {
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	f := strconv.FormatInt(frac+1000000, 10)[1:]
	f = strings.TrimRight(f, "0")
	return strconv.FormatInt(whole, 10) + "." + f + " GNOT"
}

func Render(path string) string {
	var sb strings.Builder
	sb.WriteString("# Co-op Order Book\n\n")
	sb.WriteString("Group-purchase escrow. Members pool money for one bulk order. ")
	sb.WriteString("The deposit reaches the supplier only at full funding, the balance ")
	sb.WriteString("only after members confirm delivery, and everyone is refunded ")
	sb.WriteString("if the deadline passes short.\n\n")
	if len(orders) == 0 {
		sb.WriteString("No orders yet. Call CreateOrder to open the first one.\n")
		return sb.String()
	}
	for _, o := range orders {
		sb.WriteString("## Order " + strconv.Itoa(o.id) + ": " + o.title + "\n\n")
		sb.WriteString("- Item: " + o.item + "\n")
		sb.WriteString("- State: " + o.state + "\n")
		sb.WriteString("- Raised: " + gnot(o.raised) + " of " + gnot(o.target) + "\n")
		sb.WriteString("- Released to supplier: " + gnot(o.released) + "\n")
		sb.WriteString("- Members paid: " + strconv.Itoa(len(o.members)) + "\n")
		sb.WriteString("- Delivery votes: " + strconv.Itoa(o.voteCount) + "\n")
		sb.WriteString("- Deadline height: " + strconv.FormatInt(o.deadlineHeight, 10) + "\n\n")
	}
	return sb.String()
}
