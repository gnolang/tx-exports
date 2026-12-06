// Package taverncircles implements Tavern Circles: rotating savings
// circles (ROSCAs — arisan, tandas, chit funds, susus) as a Gno.land realm.
//
// A circle is a small group that saves together. Every round, each member
// contributes the same amount and one member — in join order — receives
// the whole pot. Over len(members) rounds everyone contributes the same
// total and receives the pot exactly once. ROSCAs move billions of
// dollars a year off-chain; Tavern Circles puts the rotation, escrow, and
// default handling on-chain so no treasurer has to be trusted.
//
// The classic ROSCA failure is the early recipient who stops paying.
// Tavern Circles fixes it with a security bond: joining costs the first
// contribution plus an equal bond. The bond is returned when the circle
// completes and is slashed to cover arrears on default. Late payments
// carry a 10% penalty into a relief pool that tops up short pots, so
// punctual members are compensated before anyone else.
//
// All funds are held by the realm and move only by the rules below.
// There is no admin key, no upgrade path, and no fee extraction.
package taverncircles

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
	circlelogic "gno.land/p/g1ptnql45kpx8n7cqpuq3p7k447s2947ms6c8rku/circlelogic"
)

// Circle lifecycle states.
const (
	StatusOpen      = 0 // filling up; members can join or leave
	StatusActive    = 1 // full; rounds are running
	StatusCompleted = 2 // every member received the pot; bonds settled
	StatusCancelled = 3 // cancelled by the creator before starting
)

type Circle struct {
	id           int
	name         string
	creator      address
	contribution int64 // ugnot per member per round
	memberCap    int
	roundDur     time.Duration

	members  []address // join order == payout rotation order
	paid     []bool    // paid[i]: member i paid the current round
	arrears  []int64   // arrears[i]: principal member i owes from defaults
	owed     []int64   // owed[i]: compensation member i is owed from short pots
	bond     []int64   // bond[i]: security bond still held for member i
	defaults []int     // defaults[i]: rounds member i defaulted in this circle

	status      int
	round       int // current round, 0-based; total rounds == memberCap
	roundEndsAt time.Time
	collected   int64 // ugnot collected for the current round (excl. bonds)
	reliefPool  int64 // penalty/slash leftovers that top up short pots
	potsPaid    int
	paidOut     int64 // total ugnot sent out by this circle (pots+bonds+compensation)

	createdAt time.Time
	startedAt time.Time
}

// SaverStats is a member's cross-circle reputation record.
type SaverStats struct {
	joined    int
	completed int
	paid      int // rounds paid on time
	defaulted int // rounds defaulted
	received  int64
}

var (
	circles   avl.Tree // id (string) -> *Circle
	savers    avl.Tree // address (string) -> *SaverStats
	nextID    int
	totalPots int64 // lifetime ugnot paid out as pots across all circles
)

// ---------------------------------------------------------------------------
// Guards and small helpers
// ---------------------------------------------------------------------------

func require(check bool, msg string) {
	if !check {
		panic(msg)
	}
}

// requirePayment enforces that the caller is a direct user call and sent
// exactly `amount` ugnot. The IsUserCall guard matters: OriginSend only
// describes coins that really landed at this realm for pure EOA calls.
func requirePayment(cur realm, amount int64) {
	require(cur.Previous().IsUserCall(), "only user-call (maketx call) accepted")
	sent := unsafe.OriginSend()
	require(len(sent) == 1 && sent[0].Denom == circlelogic.Denom && sent[0].Amount == amount,
		"exact ugnot payment required")
}

// requirePaymentAtLeast is requirePayment for catch-up payments, where
// overpaying is accepted and the excess refunded by the caller.
func requirePaymentAtLeast(cur realm, amount int64) int64 {
	require(cur.Previous().IsUserCall(), "only user-call (maketx call) accepted")
	sent := unsafe.OriginSend()
	require(len(sent) == 1 && sent[0].Denom == circlelogic.Denom && sent[0].Amount >= amount,
		"ugnot payment below required amount")
	return sent[0].Amount
}

func send(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(circlelogic.Denom, amount)))
}

func mustCircle(id int) *Circle {
	v := circles.Get(strconv.Itoa(id))
	require(v != nil, "unknown circle id")
	return v.(*Circle)
}

func statsOf(addr address) *SaverStats {
	v := savers.Get(addr.String())
	if v == nil {
		s := &SaverStats{}
		savers.Set(addr.String(), s)
		return s
	}
	return v.(*SaverStats)
}

func (c *Circle) memberIndex(addr address) int {
	for i, m := range c.members {
		if m == addr {
			return i
		}
	}
	return -1
}

func (c *Circle) allPaid() bool {
	for _, p := range c.paid {
		if !p {
			return false
		}
	}
	return true
}

func emit(name string, kv ...string) {
	chain.Emit(name, kv...)
}

// ---------------------------------------------------------------------------
// Circle creation and membership
// ---------------------------------------------------------------------------

// CreateCircle opens a new savings circle. The creator becomes member #1
// (and therefore receives the first pot — the traditional host privilege,
// stated openly). The call must attach JoinCost(contribution): the first
// round's contribution plus an equal security bond.
func CreateCircle(cur realm, name string, contribution int64, memberCap int, roundHours int) int {
	ok, reason := circlelogic.ValidParams(name, contribution, memberCap, roundHours)
	require(ok, reason)
	requirePayment(cur, circlelogic.JoinCost(contribution))

	creator := cur.Previous().Address()
	nextID++
	c := &Circle{
		id:           nextID,
		name:         name,
		creator:      creator,
		contribution: contribution,
		memberCap:    memberCap,
		roundDur:     time.Duration(roundHours) * time.Hour,
		status:       StatusOpen,
		createdAt:    time.Now(),
	}
	c.addMember(creator)
	circles.Set(strconv.Itoa(c.id), c)
	statsOf(creator).joined++

	emit("CircleCreated",
		"id", strconv.Itoa(c.id),
		"creator", creator.String(),
		"contribution", strconv.FormatInt(contribution, 10),
		"memberCap", strconv.Itoa(memberCap))
	return c.id
}

// addMember appends a member who has prepaid round 1 and posted a bond.
func (c *Circle) addMember(addr address) {
	c.members = append(c.members, addr)
	c.paid = append(c.paid, true) // round 1 is prepaid at join
	c.arrears = append(c.arrears, 0)
	c.owed = append(c.owed, 0)
	c.bond = append(c.bond, c.contribution)
	c.defaults = append(c.defaults, 0)
	c.collected += c.contribution
}

// Join adds the caller to an open circle. The call must attach
// JoinCost(contribution). When the circle fills, it starts immediately:
// the prepaid first pot pays out to member #1 and round 2 begins.
func Join(cur realm, id int) {
	c := mustCircle(id)
	require(c.status == StatusOpen, "circle is not open for joining")
	caller := cur.Previous().Address()
	require(c.memberIndex(caller) < 0, "already a member")
	require(len(c.members) < c.memberCap, "circle is full")
	requirePayment(cur, circlelogic.JoinCost(c.contribution))

	c.addMember(caller)
	statsOf(caller).joined++
	emit("MemberJoined", "id", strconv.Itoa(id), "member", caller.String(),
		"members", strconv.Itoa(len(c.members)))

	if len(c.members) == c.memberCap {
		c.start(cur)
	}
}

// start activates a full circle and pays the prepaid first pot.
func (c *Circle) start(cur realm) {
	c.status = StatusActive
	c.startedAt = time.Now()
	emit("CircleStarted", "id", strconv.Itoa(c.id))
	c.payPot(cur) // round 0: everyone prepaid at join
}

// Leave removes the caller from an open (not yet started) circle and
// refunds their deposit and bond in full. The creator cannot leave;
// they cancel instead.
func Leave(cur realm, id int) {
	c := mustCircle(id)
	require(c.status == StatusOpen, "can only leave before the circle starts")
	caller := cur.Previous().Address()
	i := c.memberIndex(caller)
	require(i >= 0, "not a member")
	require(caller != c.creator, "creator must cancel instead of leaving")

	c.members = removeAddr(c.members, i)
	c.paid = removeBool(c.paid, i)
	c.arrears = removeI64(c.arrears, i)
	c.owed = removeI64(c.owed, i)
	c.bond = removeI64(c.bond, i)
	c.defaults = removeInt(c.defaults, i)
	c.collected -= c.contribution
	statsOf(caller).joined--
	send(cur, caller, circlelogic.JoinCost(c.contribution))
	emit("MemberLeft", "id", strconv.Itoa(id), "member", caller.String())
}

// CancelCircle lets the creator dissolve an open circle. Every member is
// refunded their deposit and bond in full.
func CancelCircle(cur realm, id int) {
	c := mustCircle(id)
	require(c.status == StatusOpen, "can only cancel before the circle starts")
	require(cur.Previous().Address() == c.creator, "only the creator can cancel")

	for _, m := range c.members {
		send(cur, m, circlelogic.JoinCost(c.contribution))
		statsOf(m).joined--
	}
	c.status = StatusCancelled
	emit("CircleCancelled", "id", strconv.Itoa(id))
}

// ---------------------------------------------------------------------------
// Rounds
// ---------------------------------------------------------------------------

// Contribute pays the caller's contribution for the current round. When
// the last member pays, the pot pays out immediately and the next round
// begins.
func Contribute(cur realm, id int) {
	c := mustCircle(id)
	require(c.status == StatusActive, "circle is not active")
	caller := cur.Previous().Address()
	i := c.memberIndex(caller)
	require(i >= 0, "not a member")
	require(!c.paid[i], "already paid this round")
	requirePayment(cur, c.contribution)

	c.paid[i] = true
	c.collected += c.contribution
	statsOf(caller).paid++
	emit("ContributionPaid", "id", strconv.Itoa(id), "member", caller.String(),
		"round", strconv.Itoa(c.round))

	if c.allPaid() {
		c.payPot(cur)
	}
}

// CloseRound settles a round whose deadline has passed with payments
// missing. Anyone may call it. The recipient receives what was collected
// (topped up from the relief pool), defaulters owe arrears, and the
// recipient is recorded as owed the shortfall until catch-ups or bond
// slashes compensate them.
func CloseRound(cur realm, id int) {
	c := mustCircle(id)
	require(c.status == StatusActive, "circle is not active")
	require(!time.Now().Before(c.roundEndsAt), "round deadline not reached")

	pot := circlelogic.PotAmount(c.contribution, len(c.members))
	shortfall := pot - c.collected
	recipientIdx := circlelogic.RecipientIndex(c.round, len(c.members))

	if shortfall > 0 {
		topUp := circlelogic.Min(c.reliefPool, shortfall)
		c.reliefPool -= topUp
		c.collected += topUp
		shortfall -= topUp
		c.owed[recipientIdx] += shortfall
		for i, m := range c.members {
			if !c.paid[i] {
				c.arrears[i] += c.contribution
				c.defaults[i]++
				statsOf(m).defaulted++
				emit("DefaultFlagged", "id", strconv.Itoa(id), "member", m.String(),
					"round", strconv.Itoa(c.round),
					"arrears", strconv.FormatInt(c.arrears[i], 10))
			}
		}
		emit("RoundClosedShort", "id", strconv.Itoa(id),
			"round", strconv.Itoa(c.round),
			"shortfall", strconv.FormatInt(shortfall, 10))
	}
	c.payPot(cur)
}

// CatchUp clears the caller's arrears plus the 10% penalty. The payment
// compensates members who were shorted, in join order; any leftover
// (penalty beyond the shortfall) goes to the relief pool. Overpayment is
// refunded.
func CatchUp(cur realm, id int) {
	c := mustCircle(id)
	require(c.status == StatusActive, "circle is not active")
	caller := cur.Previous().Address()
	i := c.memberIndex(caller)
	require(i >= 0, "not a member")
	require(c.arrears[i] > 0, "no arrears to clear")

	due := circlelogic.CatchUpDue(c.arrears[i])
	sent := requirePaymentAtLeast(cur, due)

	c.arrears[i] = 0
	leftover := c.payOwed(cur, due)
	c.reliefPool += leftover
	if sent > due {
		send(cur, caller, sent-due)
	}
	emit("ArrearsCleared", "id", strconv.Itoa(id), "member", caller.String(),
		"paid", strconv.FormatInt(due, 10))
}

// payPot sends the current round's collected pot to the round's
// recipient, then advances to the next round or completes the circle.
func (c *Circle) payPot(cur realm) {
	recipientIdx := circlelogic.RecipientIndex(c.round, len(c.members))
	recipient := c.members[recipientIdx]
	amount := c.collected
	c.collected = 0
	c.potsPaid++
	c.paidOut += amount
	totalPots += amount
	statsOf(recipient).received += amount
	send(cur, recipient, amount)
	emit("PotPaid", "id", strconv.Itoa(c.id),
		"round", strconv.Itoa(c.round),
		"recipient", recipient.String(),
		"amount", strconv.FormatInt(amount, 10))

	if c.round == len(c.members)-1 {
		c.complete(cur)
		return
	}
	c.round++
	for i := range c.paid {
		c.paid[i] = false
	}
	c.roundEndsAt = time.Now().Add(c.roundDur)
}

// payOwed distributes amount to members with outstanding compensation,
// in join order, and returns the undistributed remainder.
func (c *Circle) payOwed(cur realm, amount int64) int64 {
	for i, m := range c.members {
		if amount <= 0 {
			break
		}
		if c.owed[i] > 0 {
			pay := circlelogic.Min(c.owed[i], amount)
			c.owed[i] -= pay
			amount -= pay
			c.paidOut += pay
			send(cur, m, pay)
			emit("CompensationPaid", "id", strconv.Itoa(c.id), "member", m.String(),
				"amount", strconv.FormatInt(pay, 10))
		}
	}
	return amount
}

// complete settles the circle after the final pot: bonds are slashed to
// cover any remaining arrears (compensating shorted members first),
// remaining bonds are returned, and the relief pool is shared among
// members who never defaulted.
func (c *Circle) complete(cur realm) {
	c.status = StatusCompleted

	for i := range c.members {
		if c.arrears[i] > 0 {
			due := circlelogic.CatchUpDue(c.arrears[i])
			slash := circlelogic.Min(c.bond[i], due)
			c.bond[i] -= slash
			c.arrears[i] = 0 // settled by slash; any excess over the bond is written off
			leftover := c.payOwed(cur, slash)
			c.reliefPool += leftover
			emit("BondSlashed", "id", strconv.Itoa(c.id), "member", c.members[i].String(),
				"amount", strconv.FormatInt(slash, 10))
		}
	}

	for i, m := range c.members {
		if c.bond[i] > 0 {
			send(cur, m, c.bond[i])
			c.paidOut += c.bond[i]
			emit("BondReturned", "id", strconv.Itoa(c.id), "member", m.String(),
				"amount", strconv.FormatInt(c.bond[i], 10))
			c.bond[i] = 0
		}
		statsOf(m).completed++
	}

	if c.reliefPool > 0 {
		var clean []int
		for i := range c.members {
			if c.defaults[i] == 0 {
				clean = append(clean, i)
			}
		}
		if len(clean) == 0 {
			for i := range c.members {
				clean = append(clean, i)
			}
		}
		per, rem := circlelogic.SplitEqual(c.reliefPool, len(clean))
		for j, idx := range clean {
			amt := per
			if j == 0 {
				amt += rem
			}
			send(cur, c.members[idx], amt)
			c.paidOut += amt
		}
		c.reliefPool = 0
	}

	emit("CircleCompleted", "id", strconv.Itoa(c.id),
		"paidOut", strconv.FormatInt(c.paidOut, 10))
}

// ---------------------------------------------------------------------------
// Views
// ---------------------------------------------------------------------------

// CircleCount returns how many circles have ever been created.
func CircleCount() int {
	return nextID
}

// TotalPotsPaid returns lifetime ugnot paid out as pots.
func TotalPotsPaid() int64 {
	return totalPots
}

// ---------------------------------------------------------------------------
// Slice helpers
// ---------------------------------------------------------------------------

func removeAddr(s []address, i int) []address {
	return append(s[:i], s[i+1:]...)
}

func removeBool(s []bool, i int) []bool {
	return append(s[:i], s[i+1:]...)
}

func removeI64(s []int64, i int) []int64 {
	return append(s[:i], s[i+1:]...)
}

func removeInt(s []int, i int) []int {
	return append(s[:i], s[i+1:]...)
}
