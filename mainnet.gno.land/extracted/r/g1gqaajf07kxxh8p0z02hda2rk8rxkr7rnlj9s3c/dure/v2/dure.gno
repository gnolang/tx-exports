// Dure keeps rotating savings circles on-chain.
//
// A circle is a fixed list of members, a fixed contribution per round, and a
// payout order. Every member puts in the same amount each round and the whole
// pot goes to one member per round, until each member has received once. The
// form is old and everywhere: 계 in Korea, 頼母子講 in Japan, tanda in Mexico,
// chit fund in India, susu in the Caribbean, esusu in West Africa.
//
// What the chain adds is memory. Contributions, the payout order, and the
// rounds somebody missed are public and permanent, so a circle is no longer
// limited to people who already know each other.
package dure

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"errors"
	"strconv"
	"time"

	"gno.land/p/g1gqaajf07kxxh8p0z02hda2rk8rxkr7rnlj9s3c/durecore"
)

// Circle status values.
const (
	StatusOpen      = "open"
	StatusActive    = "active"
	StatusDone      = "done"
	StatusCancelled = "cancelled"
)

// Denom is the only coin a circle deals in on this chain.
const Denom = "ugnot"

// Circle is one savings circle and everything that happened in it.
type Circle struct {
	ID        int
	Name      string
	Organizer address
	Amount    int64 // ugnot each member pays per round
	RoundSecs int64 // how long a round stays open
	Seats     []*durecore.Seat
	Round     int // 0 before start, 1..len(Seats) while running
	Status    string
	CreatedAt int64
	StartedAt int64
	Deadline  int64 // unix seconds; 0 when no round is open
	Collected int64 // ugnot collected in the current round
	Payers    []address // who already paid in the current round
	History   []*RoundLog
}

// RoundLog is the permanent record of one settled round.
type RoundLog struct {
	Round     int
	Recipient address
	Pot       int64
	Payers    int
	Missed    []address
	SettledAt int64
	OnTime    bool // true when every member paid before the deadline
}

// Package state: the circles in creation order.
var (
	circles []*Circle
	nextID  = 1
)

// Errors a caller can fix. Money mistakes panic instead, because a call that
// brought the wrong amount must revert and return the coins.
var (
	ErrNotOpen       = errors.New("this circle is no longer open for joining")
	ErrAlreadyJoined = errors.New("you already joined this circle")
	ErrAlreadyActive = errors.New("this circle has already started")
	ErrNotOrganizer  = errors.New("only the organizer can do that")
	ErrNotAllJoined  = errors.New("every member must join before the circle starts")
	ErrNotRunning    = errors.New("this circle is not collecting contributions")
	ErrNoOpenRound   = errors.New("this circle has no open round")
	ErrNotDue        = errors.New("this round is not due yet")
	ErrCannotCancel  = errors.New("a circle can only be cancelled before it starts")
)

// ---------------------------------------------------------------- writes

// CreateCircle opens a new circle and returns its id.
//
// members is a comma or space separated list of g1 addresses, given in payout
// order: the first address receives round 1. The organizer must appear in it,
// because nobody may promise somebody else's money. Only the organizer is
// joined automatically; every other member has to Join before the circle can
// start, which is what makes consent explicit.
//
// amount is what each member pays per round, in ugnot. roundSecs is how long a
// round stays open before it can be settled without the missing members.
func CreateCircle(cur realm, name string, members string, amount int64, roundSecs int64) (int, error) {
	if !cur.Previous().IsUserCall() {
		panic("create a circle from a transaction, not from inside another realm")
	}
	organizer := cur.Previous().Address()

	cleanName, err := durecore.CleanName(name)
	if err != nil {
		return 0, err
	}
	addrs, err := durecore.ParseMemberList(members)
	if err != nil {
		return 0, err
	}
	if err := durecore.CheckAmount(amount); err != nil {
		return 0, err
	}
	if err := durecore.CheckRoundLength(roundSecs); err != nil {
		return 0, err
	}
	if !durecore.Has(addrs, organizer) {
		return 0, errors.New("the organizer must be one of the members")
	}

	c := &Circle{
		ID:        nextID,
		Name:      cleanName,
		Organizer: organizer,
		Amount:    amount,
		RoundSecs: roundSecs,
		Seats:     durecore.NewSeats(addrs),
		Status:    StatusOpen,
		CreatedAt: time.Now().Unix(),
	}
	nextID++
	c.Seats[findSeatIndex(c.Seats, organizer)].Joined = true
	circles = append(circles, c)

	chain.Emit("CircleCreated",
		"id", strconv.Itoa(c.ID),
		"organizer", organizer.String(),
		"members", strconv.Itoa(len(c.Seats)),
		"amount", strconv.FormatInt(amount, 10),
	)
	return c.ID, nil
}

// Join marks the caller as a willing member of circle id.
func Join(cur realm, id int) error {
	if !cur.Previous().IsUserCall() {
		panic("join from a transaction, not from inside another realm")
	}
	c, err := lookup(id)
	if err != nil {
		return err
	}
	if c.Status != StatusOpen {
		return ErrNotOpen
	}
	caller := cur.Previous().Address()
	seat := durecore.FindSeat(c.Seats, caller)
	if seat == nil {
		return durecore.ErrNotMember
	}
	if seat.Joined {
		return ErrAlreadyJoined
	}
	seat.Joined = true

	chain.Emit("MemberJoined", "id", strconv.Itoa(c.ID), "member", caller.String())
	return nil
}

// Start opens round 1 once every member has joined. Only the organizer may
// start, so the round length is set with everybody already in.
func Start(cur realm, id int) error {
	if !cur.Previous().IsUserCall() {
		panic("start from a transaction, not from inside another realm")
	}
	c, err := lookup(id)
	if err != nil {
		return err
	}
	if c.Status != StatusOpen {
		return ErrAlreadyActive
	}
	if cur.Previous().Address() != c.Organizer {
		return ErrNotOrganizer
	}
	for _, s := range c.Seats {
		if !s.Joined {
			return ErrNotAllJoined
		}
	}

	now := time.Now().Unix()
	c.Status = StatusActive
	c.Round = 1
	c.StartedAt = now
	c.Deadline = now + c.RoundSecs
	c.Collected = 0
	c.Payers = nil

	chain.Emit("CircleStarted", "id", strconv.Itoa(c.ID), "deadline", strconv.FormatInt(c.Deadline, 10))
	return nil
}

// Contribute pays the caller's share of the current round. The call must carry
// exactly the circle's amount in ugnot; anything else panics, which reverts the
// transaction and leaves the coins with the caller.
//
// When the last member pays, the pot is paid out to the round's recipient in
// the same transaction, so a circle settles the moment it is complete.
func Contribute(cur realm, id int) {
	if !cur.Previous().IsUserCall() {
		panic("contribute from a transaction, not from inside another realm")
	}
	c := mustCircle(id)
	caller := cur.Previous().Address()
	now := time.Now().Unix()

	// Every rejection below happens after the coins reached this realm, so each
	// one panics: returning would keep a payment that bought nothing. The checks
	// themselves live in contributionError and paymentMatches so they can be
	// tested without a reverted transaction.
	if err := contributionError(c, caller, now); err != nil {
		panic(err.Error())
	}
	if !paymentMatches(unsafe.OriginSend(), c.Amount) {
		panic("this call must send exactly " + durecore.FormatGnot(c.Amount) + " (" + strconv.FormatInt(c.Amount, 10) + " ugnot)")
	}
	seat := durecore.FindSeat(c.Seats, caller)

	c.Collected += c.Amount
	c.Payers = append(c.Payers, caller)
	seat.Paid++

	chain.Emit("Contribution",
		"id", strconv.Itoa(c.ID),
		"round", strconv.Itoa(c.Round),
		"member", caller.String(),
		"amount", strconv.FormatInt(c.Amount, 10),
	)

	if len(c.Payers) == len(c.Seats) {
		settleRound(cur, c, true)
	}
}

// Settle closes a round whose deadline has passed, pays whatever was collected
// to that round's recipient, and records who did not pay. Anyone may call it: a
// member waiting for their pot should not depend on the organizer showing up.
func Settle(cur realm, id int) error {
	if !cur.Previous().IsUserCall() {
		panic("settle from a transaction, not from inside another realm")
	}
	c, err := lookup(id)
	if err != nil {
		return err
	}
	if c.Status != StatusActive {
		return ErrNoOpenRound
	}
	now := time.Now().Unix()
	if now < c.Deadline {
		return ErrNotDue
	}
	settleRound(cur, c, false)
	return nil
}

// Cancel voids a circle that has not started yet. Only the organizer may, and
// only while it is still open, so no contribution is ever stranded.
func Cancel(cur realm, id int) error {
	if !cur.Previous().IsUserCall() {
		panic("cancel from a transaction, not from inside another realm")
	}
	c, err := lookup(id)
	if err != nil {
		return err
	}
	if cur.Previous().Address() != c.Organizer {
		return ErrNotOrganizer
	}
	if c.Status != StatusOpen {
		return ErrCannotCancel
	}
	c.Status = StatusCancelled
	chain.Emit("CircleCancelled", "id", strconv.Itoa(c.ID))
	return nil
}

// ---------------------------------------------------------------- internals

// settleRound pays the current pot to the round's recipient and moves the
// circle on. onTime is true only when every member paid inside the deadline.
func settleRound(cur realm, c *Circle, onTime bool) {
	idx := durecore.RecipientIndex(c.Round, len(c.Seats))
	if idx < 0 {
		panic("circle has no members to pay")
	}
	recipient := c.Seats[idx].Addr
	pot := c.Collected

	// A pot can be short when a round is settled with a member missing; paying
	// out nothing would strand those coins, so only a zero pot skips the send.
	if pot > 0 {
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(cur.Address(), recipient, chain.Coins{chain.NewCoin(Denom, pot)})
	}

	var missed []address
	for _, s := range c.Seats {
		if !durecore.Has(c.Payers, s.Addr) {
			s.Missed++
			missed = append(missed, s.Addr)
		}
	}

	now := time.Now().Unix()
	c.History = append(c.History, &RoundLog{
		Round:     c.Round,
		Recipient: recipient,
		Pot:       pot,
		Payers:    len(c.Payers),
		Missed:    missed,
		SettledAt: now,
		OnTime:    onTime,
	})
	chain.Emit("RoundSettled",
		"id", strconv.Itoa(c.ID),
		"round", strconv.Itoa(c.Round),
		"recipient", recipient.String(),
		"pot", strconv.FormatInt(pot, 10),
		"missed", strconv.Itoa(len(missed)),
	)

	c.Collected = 0
	c.Payers = nil
	if c.Round >= len(c.Seats) {
		c.Status = StatusDone
		c.Deadline = 0
		return
	}
	c.Round++
	c.Deadline = now + c.RoundSecs
}

// contributionError says why caller may not pay into c right now, or nil when
// they may. It is the whole admission rule of a contribution, kept separate
// from the panicking call so it can be tested directly.
func contributionError(c *Circle, caller address, now int64) error {
	if c.Status != StatusActive {
		return ErrNotRunning
	}
	if durecore.FindSeat(c.Seats, caller) == nil {
		return durecore.ErrNotMember
	}
	if durecore.Has(c.Payers, caller) {
		return errors.New("you already paid for round " + strconv.Itoa(c.Round))
	}
	if now > c.Deadline {
		return errors.New("round " + strconv.Itoa(c.Round) + " is past its deadline: " + durecore.Countdown(c.Deadline, now))
	}
	return nil
}

// paymentMatches reports whether the coin envelope is exactly amount ugnot.
func paymentMatches(sent chain.Coins, amount int64) bool {
	return len(sent) == 1 && sent[0].Denom == Denom && sent[0].Amount == amount
}

func lookup(id int) (*Circle, error) {
	if id < 1 || id > len(circles) {
		return nil, errors.New("no circle with id " + strconv.Itoa(id))
	}
	c := circles[id-1]
	if c.ID != id {
		return nil, errors.New("circle id mismatch")
	}
	return c, nil
}

func mustCircle(id int) *Circle {
	c, err := lookup(id)
	if err != nil {
		panic(err.Error())
	}
	return c
}

func findSeatIndex(seats []*durecore.Seat, addr address) int {
	for i, s := range seats {
		if s.Addr == addr {
			return i
		}
	}
	return -1
}

// ---------------------------------------------------------------- reads

// Record sums a member's history across every circle they are in: rounds paid,
// rounds missed, and how many circles they belong to.
func Record(addr address) (paid, missed, inCircles int) {
	for _, c := range circles {
		for _, s := range c.Seats {
			if s.Addr == addr {
				paid += s.Paid
				missed += s.Missed
				inCircles++
				break
			}
		}
	}
	return paid, missed, inCircles
}

// CircleCount is how many circles exist, cancelled ones included.
func CircleCount() int {
	return len(circles)
}

// TotalMoved is the ugnot every circle has paid out so far.
func TotalMoved() int64 {
	var total int64
	for _, c := range circles {
		for _, r := range c.History {
			total += r.Pot
		}
	}
	return total
}

// selfPkgPath is this realm's own path, used in the copy-paste commands the
// pages show.
const fallbackPkgPath = "gno.land/r/g1gqaajf07kxxh8p0z02hda2rk8rxkr7rnlj9s3c/dure"

func selfPkgPath() string {
	// Read-only: the path is printed in help text, never used to authorize.
	if p := unsafe.CurrentRealm().PkgPath(); p != "" {
		return p
	}
	return fallbackPkgPath
}
