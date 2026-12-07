package susucircle

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"errors"
	"strconv"
	"time"

	susu "gno.land/p/g1zhfyrt7m9zcehhr6peuvnwms5u78gne0udfgxz/susucircle/v1"
)

var (
	ErrNotUserCall    = errors.New("susucircle: call this directly from your wallet (gnokey maketx call, gnoweb or Adena), not through a realm or script")
	ErrSpoofedRealm   = errors.New("susucircle: realm value is not the caller's live cur")
	ErrAlreadyMember  = errors.New("susucircle: you already have a seat in this circle")
	ErrNotMember      = errors.New("susucircle: you do not have a seat in this circle")
	ErrCircleFull     = errors.New("susucircle: every seat in this circle is taken")
	ErrTooManyCircles = errors.New("susucircle: you are already in 10 open or active circles")
	ErrAlreadyPaid    = errors.New("susucircle: you have already paid into this round")
	ErrNotOrganiser   = errors.New("susucircle: only the organiser can do that")
	ErrOrganiserLeave = errors.New("susucircle: the organiser cannot leave; cancel the circle instead")
	ErrRoundNotFunded = errors.New("susucircle: the round is not fully funded yet")
	ErrInsolvent      = errors.New("susucircle: realm balance is below the coins it holds")
)

// caller returns the address of the person signing this transaction.
//
// Every action insists on a direct user call. Deposit has to: it trusts
// unsafe.OriginSend(), which only describes coins that really reached this
// realm when nothing ran in between (see "Verifying inbound Coin payments"
// in the Gno docs). The other actions follow the same rule so that every
// seat belongs to a person who can later deposit.
func caller(cur realm) address {
	if !cur.IsCurrent() {
		panic(ErrSpoofedRealm)
	}
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic(ErrNotUserCall)
	}
	return prev.Address()
}

// must turns a rule violation from the pure package into a revert.
func must(err error) {
	if err != nil {
		panic(err)
	}
}

// CreateCircle opens a new circle with room for size members, each paying
// contribution ugnot per round, with roundMinutes to fund each round. The
// organiser takes the first seat and so collects the first pot. With
// inviteOnly set, only addresses the organiser invites may join. It returns
// the new circle's id.
func CreateCircle(cur realm, name string, size int, contribution int64, roundMinutes int, inviteOnly bool) uint64 {
	who := caller(cur)
	must(susu.CheckNoPayment(unsafe.OriginSend()))

	clean, err := susu.CleanName(name)
	must(err)
	must(susu.ValidateTerms(size, contribution))
	must(susu.ValidateRoundMinutes(roundMinutes))
	if liveCount(who) >= MaxLiveCircles {
		panic(ErrTooManyCircles)
	}

	id := ids.Next()
	c := &circle{
		id:            id,
		name:          clean,
		organiser:     who,
		size:          size,
		contribution:  contribution,
		roundMinutes:  roundMinutes,
		inviteOnly:    inviteOnly,
		members:       []address{who},
		createdAt:     time.Now(),
		createdHeight: runtime.ChainHeight(),
	}
	circles.Set(key(id), c)
	c.setStatus(susu.StatusOpen)
	indexMember(who, id)

	chain.Emit("CircleCreated",
		"id", strconv.FormatUint(uint64(id), 10),
		"organiser", who.String(),
		"size", strconv.Itoa(size),
		"contribution", strconv.FormatInt(contribution, 10),
		"roundMinutes", strconv.Itoa(roundMinutes),
		"inviteOnly", strconv.FormatBool(inviteOnly),
	)
	return uint64(id)
}

// Join takes the next free seat in an open circle. Seats are paid out in
// the order they were taken. Taking the last seat starts round 1.
func Join(cur realm, id uint64) {
	who := caller(cur)
	must(susu.CheckNoPayment(unsafe.OriginSend()))

	c := mustGetCircle(id)
	_, err := susu.Next(c.status, susu.EventJoin, false)
	must(err)
	if c.memberIndex(who) >= 0 {
		panic(ErrAlreadyMember)
	}
	if c.inviteOnly && !c.isInvited(who) {
		panic(susu.ErrNotInvited)
	}
	if len(c.members) >= c.size {
		panic(ErrCircleFull) // unreachable while open, kept as a backstop
	}
	if liveCount(who) >= MaxLiveCircles {
		panic(ErrTooManyCircles)
	}

	c.members = append(c.members, who)
	indexMember(who, c.id)
	chain.Emit("MemberJoined", "id", c.num(), "member", who.String(),
		"seat", strconv.Itoa(len(c.members)))

	if len(c.members) == c.size {
		next, err := susu.Next(c.status, susu.EventFill, false)
		must(err)
		c.setStatus(next)
		c.openRound(1, time.Now())
		for _, m := range c.members {
			recordOf(m).circles++
		}
		chain.Emit("CircleStarted", "id", c.num(),
			"deadline", c.deadline.UTC().Format(time.RFC3339))
	}
}

// Leave gives up a seat in a circle that has not started yet. Members who
// joined after the leaver move up one place in the payout order.
func Leave(cur realm, id uint64) {
	who := caller(cur)
	must(susu.CheckNoPayment(unsafe.OriginSend()))

	c := mustGetCircle(id)
	_, err := susu.Next(c.status, susu.EventLeave, false)
	must(err)
	idx := c.memberIndex(who)
	if idx < 0 {
		panic(ErrNotMember)
	}
	if who == c.organiser {
		panic(ErrOrganiserLeave)
	}

	next := make([]address, 0, len(c.members)-1)
	next = append(next, c.members[:idx]...)
	next = append(next, c.members[idx+1:]...)
	c.members = next
	unindexMember(who, c.id)
	chain.Emit("MemberLeft", "id", c.num(), "member", who.String())
}

// Deposit pays the caller's contribution into the current round. Send
// exactly the circle's contribution in ugnot with the call, for example
//
//	gnokey maketx call -func Deposit -args 1 -send 1000000ugnot ...
//
// When this deposit completes the round, the pot is paid straight to the
// round's recipient in the same transaction. Paying after the round's
// deadline still counts, but is recorded as late.
func Deposit(cur realm, id uint64) {
	who := caller(cur)
	c := mustGetCircle(id)

	_, err := susu.Next(c.status, susu.EventDeposit, len(c.history) > 0)
	must(err)
	idx := c.memberIndex(who)
	if idx < 0 {
		panic(ErrNotMember)
	}
	if c.paid[idx] {
		panic(ErrAlreadyPaid)
	}
	must(susu.CheckPayment(unsafe.OriginSend(), c.contribution))

	late := susu.IsLate(time.Now(), c.deadline)
	c.paid[idx] = true
	c.late[idx] = late
	c.paidCount++
	held += c.contribution
	rec := recordOf(who)
	if late {
		rec.late++
	} else {
		rec.onTime++
	}
	chain.Emit("Deposited", "id", c.num(), "member", who.String(),
		"round", strconv.Itoa(c.round), "amount", strconv.FormatInt(c.contribution, 10),
		"late", strconv.FormatBool(late))

	self := cur.Address()
	if susu.IsRoundFunded(c.paidCount, c.size) {
		c.settle(banker.NewBanker(banker.BankerTypeRealmSend, cur), self)
	}
	assertSolvent(self)
}

// settle pays a fully funded round to its recipient and opens the next
// round. All bookkeeping happens before the coins move, and the coins go
// to a member's own account, so there is no callback to re-enter through.
func (c *circle) settle(bk banker.Banker, self address) {
	if !susu.IsRoundFunded(c.paidCount, c.size) {
		panic(ErrRoundNotFunded)
	}
	_, err := susu.Next(c.status, susu.EventPayout, len(c.history) > 0)
	must(err)
	to, ok := c.recipient()
	if !ok {
		panic(ErrRoundNotFunded)
	}
	amount := c.pot()
	if amount != susu.PotSize(c.size, c.contribution) {
		panic(ErrRoundNotFunded)
	}

	c.history = append(c.history, payout{
		round:     c.round,
		recipient: to,
		amount:    amount,
		height:    runtime.ChainHeight(),
		at:        time.Now(),
	})
	held -= amount
	paidOutTotal += amount
	payoutCount++
	paidRound := c.round

	if susu.IsLastRound(c.round, c.size) {
		next, err := susu.Next(c.status, susu.EventFinish, true)
		must(err)
		c.setStatus(next)
		c.paid = nil
		c.late = nil
		c.paidCount = 0
	} else {
		// The next round's clock starts when this one pays out.
		c.openRound(c.round+1, time.Now())
	}

	bk.SendCoins(self, to, chain.Coins{{Denom: susu.Denom, Amount: amount}})
	chain.Emit("PotPaid", "id", c.num(), "round", strconv.Itoa(paidRound),
		"recipient", to.String(), "amount", strconv.FormatInt(amount, 10))
	if c.status == susu.StatusCompleted {
		chain.Emit("CircleCompleted", "id", c.num())
	}
}

// Cancel closes a circle before anyone has collected a pot. Whoever has
// already paid into the current round gets their contribution back.
// Only the organiser can cancel.
func Cancel(cur realm, id uint64) {
	who := caller(cur)
	must(susu.CheckNoPayment(unsafe.OriginSend()))

	c := mustGetCircle(id)
	if who != c.organiser {
		panic(ErrNotOrganiser)
	}
	next, err := susu.Next(c.status, susu.EventCancel, len(c.history) > 0)
	must(err)

	// Work out the refunds and update every balance first ...
	var owed []refund
	for i, paid := range c.paid {
		if paid {
			owed = append(owed, refund{member: c.members[i], amount: c.contribution})
		}
	}
	for _, r := range owed {
		held -= r.amount
	}
	c.refunds = owed
	c.paid = nil
	c.late = nil
	c.paidCount = 0
	c.setStatus(next)

	// ... then move the coins.
	self := cur.Address()
	c.payRefunds(cur, self)
	chain.Emit("CircleCancelled", "id", c.num())
	assertSolvent(self)
}

// payRefunds sends every recorded refund. Callers must already have taken
// the amounts out of held.
func (c *circle) payRefunds(cur realm, self address) {
	if len(c.refunds) == 0 {
		return
	}
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	for _, r := range c.refunds {
		bk.SendCoins(self, r.member, chain.Coins{{Denom: susu.Denom, Amount: r.amount}})
		chain.Emit("Refunded", "id", c.num(), "member", r.member.String(),
			"amount", strconv.FormatInt(r.amount, 10))
	}
}

// assertSolvent is a last line of defence: after any money movement, the
// realm must still own at least what it owes to open rounds.
func assertSolvent(self address) {
	bal := banker.NewReadonlyBanker().GetCoins(self).AmountOf(susu.Denom)
	if bal < held {
		panic(ErrInsolvent)
	}
}
