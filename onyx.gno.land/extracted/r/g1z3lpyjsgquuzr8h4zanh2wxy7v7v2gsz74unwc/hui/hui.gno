// Package hui runs rotating savings circles ("hui", 標會, tanda, susu,
// chit fund) where the pot never passes through the organizer's hands.
//
// A circle has N members and N rounds. Every round each member pays the same
// contribution into this realm, and one member takes the whole pot. In "bid"
// circles the members who have not taken a pot yet bid a discount to take it
// early; the discount is shared by everyone else who paid that round. In
// "order" circles the pot goes to members in the order they joined.
//
// Members lock a deposit when they join. If a member misses a round, the
// deposit pays for them so the pot is still full; what the deposit cannot cover
// is recorded against that member's address, and that member can no longer
// win a pot. Remaining deposits are returned when the last round settles.
//
// The organizer only sets the rules. It cannot move coins, change the order,
// add members after the circle is full, or see anything other members cannot.
package hui

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"

	"gno.land/p/g1z3lpyjsgquuzr8h4zanh2wxy7v7v2gsz74unwc/rosca"
)

const (
	denom = "ugnot"

	ModeBid   = "bid"
	ModeOrder = "order"

	StatusForming   = "forming"
	StatusRunning   = "running"
	StatusFinished  = "finished"
	StatusCancelled = "cancelled"

	minMembers   = 2
	maxMembers   = 12
	minPeriod    = 30                 // seconds; short periods are for demos
	maxPeriod    = 366 * 24 * 60 * 60 // one year
	maxDeposit   = maxMembers - 1     // deposit can cover at most N-1 rounds
	maxNameLen   = 64
	defaultCapBp = 3000 // a bid can give up at most 30% of the pot
)

// Circle is one savings circle. All fields are unexported to callers of the
// realm: they only ever see copies through Render and the JSON views.
type Circle struct {
	id           int
	name         string
	organizer    address
	contribution int64 // ugnot per member per round
	size         int
	period       int64 // seconds per round
	depositUnits int   // deposit = depositUnits * contribution
	mode         string
	capBps       int
	allow        []address // empty: anyone may join
	members      []*member
	rounds       []*round // one entry per round, created when the circle starts
	status       string
	createdAt    int64
	start        int64 // unix time round 1 opened
	settled      int   // number of settled rounds
	bidSeq       int
}

type member struct {
	addr      address
	joinedAt  int64
	deposit   int64 // what is left of the deposit
	wonRound  int   // 0 = has not taken a pot
	shortfall int64 // missed contributions the deposit could not cover
}

type round struct {
	n         int
	paid      []bool  // by member index
	covered   []int64 // paid from the deposit, by member index
	missing   []int64 // not paid at all, by member index
	bids      []rosca.Bid
	winner    int // member index, -1 = nobody could take it
	pot       int64
	payout    int64
	discount  int64
	dividends []int64 // by member index
	settledAt int64
}

var (
	circles avl.Tree // zero-padded id -> *Circle
	nextID  = 1
)

func key(id int) string {
	s := strconv.Itoa(id)
	return strings.Repeat("0", 10-len(s)) + s
}

func mustGet(id int) *Circle {
	c, ok := circles.Get(key(id)).(*Circle)
	if !ok {
		panic("circle " + strconv.Itoa(id) + " does not exist")
	}
	return c
}

func caller(cur realm) address {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	return cur.Previous().Address()
}

// paidIn returns the ugnot attached to this call. It insists on a direct user
// call (gnokey maketx call / wallet), the only case where the -send coins are
// guaranteed to have reached this realm. See docs/resources/effective-gno.md,
// "Verifying inbound Coin payments": the IsUserCall guard and the OriginSend
// amount check must stay together.
func paidIn(cur realm) int64 {
	if !cur.Previous().IsUserCall() {
		panic("payments must come straight from a wallet (maketx call), not through another realm or maketx run")
	}
	sent := unsafe.OriginSend()
	for _, c := range sent {
		if c.Denom != denom {
			panic("only " + denom + " is accepted")
		}
	}
	return sent.AmountOf(denom)
}

// noCoins rejects coins attached to a call that does not take any, so a
// mistaken -send cannot get stuck in the realm.
func noCoins() {
	if !unsafe.OriginSend().IsZero() {
		panic("this call does not take coins; send nothing")
	}
}

func send(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{{denom, amount}})
}

func now() int64 { return time.Now().Unix() }

// CreateCircle opens a new circle for members to join. It costs nothing and
// the organizer does not become a member unless they also call Join.
//
//   - contribution: ugnot each member pays every round (1 GNOT = 1000000)
//   - size: number of members and rounds, 2 to 12
//   - periodSeconds: length of a round
//   - depositRounds: deposit locked at Join, in contributions (0 to size-1)
//   - mode: "bid" (members bid a discount to take the pot early) or "order"
//   - maxBidPercent: in bid circles, the largest discount as % of the pot (1-50; 0 = 30)
//   - allowlist: comma-separated g1 addresses allowed to join, empty = open
func CreateCircle(cur realm, name string, contribution int64, size int, periodSeconds int64, depositRounds int, mode string, maxBidPercent int, allowlist string) int {
	noCoins()
	org := caller(cur)

	name = strings.TrimSpace(name)
	if name == "" || len(name) > maxNameLen {
		panic("name must be 1 to " + strconv.Itoa(maxNameLen) + " characters")
	}
	for _, r := range name {
		if r < 0x20 || r == 0x7f || strings.ContainsRune("|[]<>`\\\"", r) {
			panic("name cannot contain control characters or the characters | [ ] < > ` \\ \"")
		}
	}
	if contribution < 1000 {
		panic("contribution must be at least 1000ugnot")
	}
	if size < minMembers || size > maxMembers {
		panic("size must be between 2 and 12 members")
	}
	if contribution > 1_000_000_000_000/int64(size) {
		panic("contribution too large for this many members")
	}
	if periodSeconds < minPeriod || periodSeconds > maxPeriod {
		panic("periodSeconds must be between 30 seconds and one year")
	}
	if depositRounds < 0 || depositRounds > size-1 {
		panic("depositRounds must be between 0 and size-1")
	}
	if mode != ModeBid && mode != ModeOrder {
		panic(`mode must be "bid" or "order"`)
	}
	capBps := defaultCapBp
	if mode == ModeBid && maxBidPercent != 0 {
		if maxBidPercent < 1 || maxBidPercent > 50 {
			panic("maxBidPercent must be between 1 and 50")
		}
		capBps = maxBidPercent * 100
	}

	var allow []address
	for _, part := range strings.Split(allowlist, ",") {
		part = strings.TrimSpace(part)
		if part == "" {
			continue
		}
		a := address(part)
		if !a.IsValid() {
			panic("invalid address in allowlist: " + part)
		}
		allow = append(allow, a)
	}
	if len(allow) > 0 && len(allow) < size {
		panic("allowlist has fewer addresses than the circle has seats")
	}

	c := &Circle{
		id:           nextID,
		name:         name,
		organizer:    org,
		contribution: contribution,
		size:         size,
		period:       periodSeconds,
		depositUnits: depositRounds,
		mode:         mode,
		capBps:       capBps,
		allow:        allow,
		status:       StatusForming,
		createdAt:    now(),
	}
	circles.Set(key(c.id), c)
	nextID++

	chain.Emit("CircleCreated", "id", strconv.Itoa(c.id), "organizer", org.String(), "mode", mode)
	return c.id
}

// Join takes a seat and locks the deposit. Send exactly
// depositRounds x contribution ugnot (nothing if the deposit is 0).
// The circle starts the moment the last seat is taken.
func Join(cur realm, id int) {
	who := caller(cur)
	amount := paidIn(cur)
	c := mustGet(id)

	if c.status != StatusForming {
		panic("this circle is no longer taking members")
	}
	if c.indexOf(who) >= 0 {
		panic("you already have a seat in this circle")
	}
	if len(c.allow) > 0 && !containsAddr(c.allow, who) {
		panic("this circle is invite-only and your address is not on its list")
	}
	want := c.deposit()
	if amount != want {
		panic(ufmt.Sprintf("send exactly %dugnot as deposit (you sent %dugnot)", want, amount))
	}

	t := now()
	c.members = append(c.members, &member{addr: who, joinedAt: t, deposit: amount})
	chain.Emit("Joined", "id", strconv.Itoa(id), "member", who.String())

	if len(c.members) == c.size {
		c.status = StatusRunning
		c.start = t
		for n := 1; n <= c.size; n++ {
			c.rounds = append(c.rounds, &round{
				n:         n,
				paid:      make([]bool, c.size),
				covered:   make([]int64, c.size),
				missing:   make([]int64, c.size),
				dividends: make([]int64, c.size),
				winner:    -1,
			})
		}
		chain.Emit("Started", "id", strconv.Itoa(id))
	}
}

// Leave gives the seat back and refunds the deposit, while the circle is
// still forming.
func Leave(cur realm, id int) {
	who := caller(cur)
	noCoins()
	c := mustGet(id)
	if c.status != StatusForming {
		panic("you can only leave before the circle starts")
	}
	i := c.indexOf(who)
	if i < 0 {
		panic("you are not a member of this circle")
	}
	refund := c.members[i].deposit
	c.members = append(c.members[:i], c.members[i+1:]...)
	send(cur, who, refund)
	chain.Emit("Left", "id", strconv.Itoa(id), "member", who.String())
}

// Cancel closes a circle that has not started and refunds every deposit.
// Only the organizer can cancel, and only before the circle is full.
func Cancel(cur realm, id int) {
	who := caller(cur)
	noCoins()
	c := mustGet(id)
	if who != c.organizer {
		panic("only the organizer can cancel")
	}
	if c.status != StatusForming {
		panic("a circle can only be cancelled before it starts")
	}
	c.status = StatusCancelled
	for _, m := range c.members {
		refund := m.deposit
		m.deposit = 0
		send(cur, m.addr, refund)
	}
	chain.Emit("Cancelled", "id", strconv.Itoa(id))
}

// Pay puts this round's contribution into the pot. Send exactly the
// contribution. Payments close when the round is due; after that the
// deposit covers anyone who did not pay.
func Pay(cur realm, id int) {
	who := caller(cur)
	amount := paidIn(cur)
	c := mustGet(id)
	r, i := c.openRoundFor(who)

	if r.paid[i] {
		panic(ufmt.Sprintf("you already paid round %d", r.n))
	}
	if amount != c.contribution {
		panic(ufmt.Sprintf("send exactly %dugnot (you sent %dugnot)", c.contribution, amount))
	}
	r.paid[i] = true
	chain.Emit("Paid", "id", strconv.Itoa(id), "round", strconv.Itoa(r.n), "member", who.String())
}

// Bid offers to take this round's pot early for a discount (in ugnot) that is
// shared by the other members who paid. Bid circles only. You must have paid
// this round, must not have taken a pot already, and must beat the current
// highest bid. Bids are public and cannot be withdrawn.
func Bid(cur realm, id int, discount int64) {
	who := caller(cur)
	noCoins()
	c := mustGet(id)
	if c.mode != ModeBid {
		panic("this circle pays out in join order; there is no bidding")
	}
	r, i := c.openRoundFor(who)
	m := c.members[i]

	if m.wonRound != 0 {
		panic(ufmt.Sprintf("you already took the pot in round %d", m.wonRound))
	}
	if m.shortfall > 0 {
		panic("members with an unpaid shortfall cannot take a pot")
	}
	if !r.paid[i] {
		panic("pay this round first, then bid")
	}
	if discount <= 0 {
		panic("a bid must give up at least 1ugnot")
	}
	limit := rosca.MaxDiscount(c.fullPot(), c.capBps)
	if discount > limit {
		panic(ufmt.Sprintf("the most you can bid is %dugnot (%d%% of the pot)", limit, c.capBps/100))
	}
	if best, ok := rosca.HighestBid(r.bids); ok && discount <= best.Discount {
		panic(ufmt.Sprintf("bid more than the current highest bid of %dugnot", best.Discount))
	}
	c.bidSeq++
	r.bids = append(r.bids, rosca.Bid{Member: i, Discount: discount, Seq: c.bidSeq})
	chain.Emit("Bid", "id", strconv.Itoa(id), "round", strconv.Itoa(r.n), "member", who.String(), "discount", strconv.FormatInt(discount, 10))
}

// Settle closes the next unsettled round. Anyone can call it once the round
// is due. It can also be called early when everyone has paid and the winner
// is already certain (order circles, or the last open seat in a bid circle).
//
// Settling: missed contributions are taken from the missing member's deposit;
// the pot goes to the winner minus their discount; the discount is split
// between the other members who paid; after the last round the remaining
// deposits go back to their owners.
func Settle(cur realm, id int) {
	caller(cur)
	noCoins()
	c := mustGet(id)
	if c.status != StatusRunning {
		panic("only a running circle can be settled")
	}
	r := c.rounds[c.settled]
	t := now()
	due := c.dueAt(r.n)
	if t < due && !c.canSettleEarly(r) {
		panic(ufmt.Sprintf("round %d is due in %ds; settle after that, or once everyone has paid", r.n, due-t))
	}

	// 1. who paid, and cover the rest from deposits
	var pot int64
	for i, m := range c.members {
		if r.paid[i] {
			pot += c.contribution
			continue
		}
		from, short := rosca.Cover(c.contribution, m.deposit)
		m.deposit -= from
		m.shortfall += short
		r.covered[i] = from
		r.missing[i] = short
		pot += from
	}
	r.pot = pot

	// 2. who takes the pot
	r.winner = c.pickWinner(r)

	// 3. pay out
	if r.winner >= 0 {
		for _, b := range r.bids {
			if b.Member == r.winner {
				r.discount = b.Discount
			}
		}
		if r.discount > 0 {
			// a bid was capped on the full pot; never give up more than was collected
			if r.discount > pot {
				r.discount = pot
			}
		}
		payout, shared := rosca.Payout(pot, r.discount)
		r.payout = payout
		c.members[r.winner].wonRound = r.n
		send(cur, c.members[r.winner].addr, payout)
		c.share(cur, r, shared, r.winner)
	} else {
		// nobody in good standing is left to take it: hand the pot back to
		// the members who put money in this round
		c.share(cur, r, pot, -1)
	}

	r.settledAt = t
	c.settled++
	chain.Emit("Settled", "id", strconv.Itoa(id), "round", strconv.Itoa(r.n), "winner", c.winnerAddr(r), "payout", strconv.FormatInt(r.payout, 10))

	// 4. last round: return deposits
	if c.settled == c.size {
		c.status = StatusFinished
		for _, m := range c.members {
			refund := m.deposit
			m.deposit = 0
			send(cur, m.addr, refund)
		}
		chain.Emit("Finished", "id", strconv.Itoa(id))
	}
}

// share splits amount evenly between the members who contributed to round r
// (paid or covered), except the member at index skip.
func (c *Circle) share(cur realm, r *round, amount int64, skip int) {
	if amount <= 0 {
		return
	}
	var who []int
	for i := range c.members {
		if i == skip {
			continue
		}
		if skip >= 0 && r.earnsDividend(i) || skip < 0 && (r.paid[i] || r.covered[i] > 0) {
			who = append(who, i)
		}
	}
	if len(who) == 0 {
		// nobody else contributed: the winner keeps it
		if skip >= 0 {
			r.payout += amount
			send(cur, c.members[skip].addr, amount)
		}
		return
	}
	parts := rosca.SplitEven(amount, len(who))
	for k, i := range who {
		r.dividends[i] = parts[k]
		send(cur, c.members[i].addr, parts[k])
	}
}

func (c *Circle) pickWinner(r *round) int {
	if c.mode == ModeBid {
		var valid []rosca.Bid
		for _, b := range r.bids {
			if c.eligible(b.Member) {
				valid = append(valid, b)
			}
		}
		if best, ok := rosca.HighestBid(valid); ok {
			return best.Member
		}
	}
	// order circles, or nobody bid: the earliest member still waiting
	for i := range c.members {
		if c.eligible(i) {
			return i
		}
	}
	return -1
}

func (c *Circle) eligible(i int) bool {
	m := c.members[i]
	return m.wonRound == 0 && m.shortfall == 0
}

// canSettleEarly: everyone has paid and waiting would not change the winner.
func (c *Circle) canSettleEarly(r *round) bool {
	for i := range c.members {
		if !r.paid[i] {
			return false
		}
	}
	if c.mode == ModeOrder {
		return true
	}
	waiting := 0
	for i := range c.members {
		if c.eligible(i) {
			waiting++
		}
	}
	return waiting <= 1
}

// openRoundFor returns the round that is taking payments now and the caller's
// seat. It panics with a plain explanation when there is none.
func (c *Circle) openRoundFor(who address) (*round, int) {
	if c.status == StatusForming {
		panic(ufmt.Sprintf("the circle has not started: %d of %d seats taken", len(c.members), c.size))
	}
	if c.status != StatusRunning {
		panic("this circle is " + c.status)
	}
	i := c.indexOf(who)
	if i < 0 {
		panic("you are not a member of this circle")
	}
	r := c.rounds[c.settled]
	if now() >= c.dueAt(r.n) {
		panic(ufmt.Sprintf("round %d is past due and waiting to be settled; call Settle first", r.n))
	}
	return r, i
}

// dueAt is when round n closes. Rounds keep a fixed schedule from the start,
// but a round never closes less than one period after the previous round was
// settled, so a late Settle does not leave the next rounds already past due
// (which would take missed payments out of deposits before anyone could pay).
func (c *Circle) dueAt(n int) int64 {
	var prev int64
	if n > 1 && n-2 < len(c.rounds) {
		prev = c.rounds[n-2].settledAt
	}
	return rosca.DueAfter(c.start, c.period, n, prev)
}

// earnsDividend: a share of the winning bid goes to members who put in the
// whole contribution this round, by paying or from their deposit. A member
// whose deposit only covered part of it gets no share.
func (r *round) earnsDividend(i int) bool {
	return r.paid[i] || r.covered[i] > 0 && r.missing[i] == 0
}

func (c *Circle) indexOf(a address) int {
	for i, m := range c.members {
		if m.addr == a {
			return i
		}
	}
	return -1
}

func (c *Circle) deposit() int64 { return c.contribution * int64(c.depositUnits) }
func (c *Circle) fullPot() int64 { return c.contribution * int64(c.size) }
func (c *Circle) winnerAddr(r *round) string {
	if r.winner < 0 {
		return ""
	}
	return c.members[r.winner].addr.String()
}

func containsAddr(list []address, a address) bool {
	for _, x := range list {
		if x == a {
			return true
		}
	}
	return false
}
