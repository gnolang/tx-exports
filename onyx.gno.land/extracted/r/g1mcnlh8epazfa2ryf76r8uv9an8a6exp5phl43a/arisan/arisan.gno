// Package arisan implements an on-chain rotating savings circle (arisan)
// in native GNOT on Gno.land.
//
// A group of members agrees on a fixed contribution per round. Every round
// each member contributes that amount; the whole pot is paid to one member,
// rotating in join order, until every member has received the pot once.
// This is the Indonesian arisan pattern, enforced by the realm.
//
// Round rules:
//   - A circle is created Open; members join until it is full (auto-start)
//     or the creator starts it early with at least 2 members.
//   - Each round a member contributes exactly Contribution ugnot, sent with
//     the call (--send). The send envelope is trusted only for direct user
//     calls (see Contribute).
//   - Anyone can call AdvanceRound once every member has contributed OR the
//     round deadline has passed. The pot goes to the member whose turn it
//     is; if that member missed this round, the pot goes to the next member
//     in rotation order who did contribute. A member who misses a round
//     loses that cycle's turn (recorded in Missed) but stays in the circle
//     for later rounds. If nobody contributed, the round just advances
//     with no payout.
//   - After len(Members) rounds every member has had one scheduled turn
//     and the circle is Finished. The pot is paid out in full every round,
//     so the realm never holds funds after a round settles.
//   - Contributions are still accepted after the deadline until the round
//     is advanced (late payers keep their turn).
//   - The creator can only cancel while the circle is Open, before any
//     contribution is possible — so no funds can ever be trapped by a cancel.
//
// Design note (vs the EVM version): a Gno realm cannot deploy new realms
// at runtime, so there is no per-circle contract. One realm holds a
// registry of circles (map id -> *Circle); the "factory" is the realm
// itself (CreateCircle / CircleCount / CircleIDs).
package arisan

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"time"
)

// Denom is the native GNOT denomination. 1 GNOT = 1_000_000 ugnot.
const Denom = "ugnot"

const (
	// MinMembers is the smallest circle that can start.
	MinMembers = 2
	// MaxMembers caps the circle size so the recipient search stays cheap.
	MaxMembers = 20
	// MinRoundDuration is the shortest allowed round (60 seconds).
	MinRoundDuration = 60 * time.Second
)

// Status is a circle's lifecycle state.
type Status int

const (
	StatusOpen Status = iota
	StatusActive
	StatusFinished
	StatusCancelled
)

func (s Status) String() string {
	switch s {
	case StatusOpen:
		return "Open"
	case StatusActive:
		return "Active"
	case StatusFinished:
		return "Finished"
	case StatusCancelled:
		return "Cancelled"
	default:
		return "Unknown"
	}
}

// Circle is one rotating savings circle.
type Circle struct {
	ID            uint64
	Creator       address
	Name          string
	Contribution  int64 // ugnot per round, fixed
	MaxMembers    int
	RoundDuration time.Duration

	Status        Status
	Members       []address
	CurrentRound  int // 0 while Open, 1-based while Active/Finished
	RoundDeadline time.Time
	TotalPaidOut  int64 // ugnot paid out over all settled rounds

	// Current-round bookkeeping, reset by AdvanceRound.
	Contributed       map[address]bool
	RoundPot          int64
	RoundContributors int

	// History, indexed by 1-based round number. Recipients holds the zero
	// address for a round with no payout.
	Recipients map[int]address
	Payouts    map[int]int64
	Missed     map[address]int // rounds missed per member, all rounds
}

// isMember reports whether addr is a member of the circle.
func (c *Circle) isMember(addr address) bool {
	for _, m := range c.Members {
		if m == addr {
			return true
		}
	}
	return false
}

// memberIndex returns the member's join-order index, or -1 if not a member.
func (c *Circle) memberIndex(addr address) int {
	for i, m := range c.Members {
		if m == addr {
			return i
		}
	}
	return -1
}

// scheduledRecipient returns the member whose turn the given 1-based round is.
func (c *Circle) scheduledRecipient(round int) address {
	return c.Members[(round-1)%len(c.Members)]
}

// canAdvance reports whether the current round can be settled.
func (c *Circle) canAdvance() bool {
	if c.Status != StatusActive {
		return false
	}
	return c.RoundContributors == len(c.Members) || !time.Now().Before(c.RoundDeadline)
}

// ---------------------------------------------------------------------------
// Realm state
// ---------------------------------------------------------------------------

var (
	circles      map[uint64]*Circle
	nextCircleID uint64
)

func init() {
	circles = make(map[uint64]*Circle)
	nextCircleID = 1
}

// ---------------------------------------------------------------------------
// Mutating calls
// ---------------------------------------------------------------------------

// CreateCircle creates a new circle. The caller becomes the creator and
// member #0, so they receive the first round's pot. Returns the circle id.
func CreateCircle(cur realm, name string, contribution int64, maxMembers int, roundDuration time.Duration) uint64 {
	require(contribution > 0, "contribution must be positive")
	require(maxMembers >= MinMembers && maxMembers <= MaxMembers, "maxMembers must be between 2 and 20")
	require(roundDuration >= MinRoundDuration, "roundDuration must be at least 60s")
	caller := cur.Previous().Address()
	id := nextCircleID
	nextCircleID++
	circles[id] = &Circle{
		ID:            id,
		Creator:       caller,
		Name:          name,
		Contribution:  contribution,
		MaxMembers:    maxMembers,
		RoundDuration: roundDuration,
		Status:        StatusOpen,
		Members:       []address{caller},
		Contributed:   make(map[address]bool),
		Recipients:    make(map[int]address),
		Payouts:       make(map[int]int64),
		Missed:        make(map[address]int),
	}
	return id
}

// Join adds the caller to an Open circle. The circle auto-starts when full.
func Join(cur realm, id uint64) {
	c := mustGetCircle(id)
	require(c.Status == StatusOpen, "circle is not open")
	caller := cur.Previous().Address()
	require(!c.isMember(caller), "already a member")
	require(len(c.Members) < c.MaxMembers, "circle is full")
	c.Members = append(c.Members, caller)
	if len(c.Members) == c.MaxMembers {
		startCircle(c)
	}
}

// Start starts the circle early. Creator only, needs at least 2 members.
func Start(cur realm, id uint64) {
	c := mustGetCircle(id)
	require(cur.Previous().Address() == c.Creator, "only the creator can start")
	require(c.Status == StatusOpen, "circle is not open")
	require(len(c.Members) >= MinMembers, "need at least 2 members")
	startCircle(c)
}

// Cancel cancels the circle before it starts. Creator only. No funds can
// be held yet because contributions require an Active circle.
func Cancel(cur realm, id uint64) {
	c := mustGetCircle(id)
	require(cur.Previous().Address() == c.Creator, "only the creator can cancel")
	require(c.Status == StatusOpen, "circle is not open")
	c.Status = StatusCancelled
}

// Contribute pays this round's fixed contribution in ugnot, sent with the
// call (--send). One contribution per member per round.
//
// Only direct user calls are accepted: unsafe.OriginSend() describes a
// real receipt at this realm only when the caller is a pure EOA. An
// intermediate code realm could attach --send to the tx but spend the
// envelope elsewhere, leaving OriginSend() describing a phantom payment.
func Contribute(cur realm, id uint64) {
	c := mustGetCircle(id)
	require(c.Status == StatusActive, "circle is not active")
	require(cur.Previous().IsUserCall(), "only direct user calls can contribute")
	caller := cur.Previous().Address()
	require(c.isMember(caller), "not a member")
	require(!c.Contributed[caller], "already contributed this round")
	sent := unsafe.OriginSend()
	require(len(sent) == 1 && sent.AmountOf(Denom) == c.Contribution, "must send exactly the contribution in ugnot")
	c.Contributed[caller] = true
	c.RoundPot += c.Contribution
	c.RoundContributors++
}

// AdvanceRound settles the current round and opens the next one. Callable
// by anyone once every member contributed or the round deadline passed.
func AdvanceRound(cur realm, id uint64) {
	c := mustGetCircle(id)
	require(c.Status == StatusActive, "circle is not active")
	require(c.canAdvance(), "round is not ready")

	round := c.CurrentRound
	pot := c.RoundPot

	// The scheduled recipient is the member whose turn this round is,
	// rotating in join order. If they missed the round, the pot goes to
	// the next member in rotation who did contribute.
	recipient := address("")
	scheduled := (round - 1) % len(c.Members)
	for k := 0; k < len(c.Members); k++ {
		candidate := c.Members[(scheduled+k)%len(c.Members)]
		if c.Contributed[candidate] {
			recipient = candidate
			break
		}
	}

	// Record missed rounds for transparency.
	for _, m := range c.Members {
		if !c.Contributed[m] {
			c.Missed[m]++
		}
	}

	payout := int64(0)
	if recipient != address("") {
		payout = pot
	}
	c.Recipients[round] = recipient
	c.Payouts[round] = payout
	c.TotalPaidOut += payout

	// Effects before the external transfer.
	if round >= len(c.Members) {
		c.Status = StatusFinished
		c.CurrentRound = round + 1
		c.RoundDeadline = time.Time{}
	} else {
		c.CurrentRound = round + 1
		c.RoundDeadline = time.Now().Add(c.RoundDuration)
	}
	c.Contributed = make(map[address]bool)
	c.RoundPot = 0
	c.RoundContributors = 0

	if payout > 0 {
		banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		banker_.SendCoins(cur.Address(), recipient, chain.Coins{chain.NewCoin(Denom, payout)})
	}
}

func startCircle(c *Circle) {
	c.Status = StatusActive
	c.CurrentRound = 1
	c.RoundDeadline = time.Now().Add(c.RoundDuration)
}

// ---------------------------------------------------------------------------
// Views
// ---------------------------------------------------------------------------

// CircleCount returns the number of circles ever created.
func CircleCount(_ realm) int {
	return len(circles)
}

// CircleIDs returns all circle ids in creation order.
func CircleIDs(_ realm) []uint64 {
	return circleIDs()
}

func circleIDs() []uint64 {
	ids := make([]uint64, 0, len(circles))
	for id := uint64(1); id < nextCircleID; id++ {
		if _, ok := circles[id]; ok {
			ids = append(ids, id)
		}
	}
	return ids
}

// GetCircle returns the circle with the given id.
func GetCircle(_ realm, id uint64) *Circle {
	return mustGetCircle(id)
}

// GetStatus returns the circle's status string.
func GetStatus(_ realm, id uint64) string {
	return mustGetCircle(id).Status.String()
}

// IsMember reports whether addr is a member of the circle.
func IsMember(_ realm, id uint64, member address) bool {
	return mustGetCircle(id).isMember(member)
}

// GetMembers returns the circle's members in join order.
func GetMembers(_ realm, id uint64) []address {
	members := mustGetCircle(id).Members
	out := make([]address, len(members))
	copy(out, members)
	return out
}

// GetCurrentRound returns the 1-based current round (0 while Open).
func GetCurrentRound(_ realm, id uint64) int {
	return mustGetCircle(id).CurrentRound
}

// GetCurrentPot returns the pot collected so far this round (ugnot).
func GetCurrentPot(_ realm, id uint64) int64 {
	return mustGetCircle(id).RoundPot
}

// GetTotalPaidOut returns the total ugnot paid out over all settled rounds.
func GetTotalPaidOut(_ realm, id uint64) int64 {
	return mustGetCircle(id).TotalPaidOut
}

// GetRoundRecipient returns the recipient of a settled round, or the zero
// address if that round had no payout.
func GetRoundRecipient(_ realm, id uint64, round int) address {
	return mustGetCircle(id).Recipients[round]
}

// GetRoundPayout returns the payout of a settled round (ugnot).
func GetRoundPayout(_ realm, id uint64, round int) int64 {
	return mustGetCircle(id).Payouts[round]
}

// GetMissedRounds returns how many rounds a member has missed.
func GetMissedRounds(_ realm, id uint64, member address) int {
	return mustGetCircle(id).Missed[member]
}

// HasContributed reports whether a member contributed this round.
func HasContributed(_ realm, id uint64, member address) bool {
	return mustGetCircle(id).Contributed[member]
}

// CanAdvance reports whether the current round can be settled.
func CanAdvance(_ realm, id uint64) bool {
	return mustGetCircle(id).canAdvance()
}

// ScheduledRecipient returns the member scheduled to receive this round's pot.
func ScheduledRecipient(_ realm, id uint64) address {
	c := mustGetCircle(id)
	require(c.Status == StatusActive, "circle is not active")
	return c.scheduledRecipient(c.CurrentRound)
}

// RealmBalance returns the realm's current ugnot balance (all circles'
// unsettled pots combined).
func RealmBalance(cur realm) int64 {
	banker_ := banker.NewReadonlyBanker()
	return banker_.GetCoin(cur.Address(), Denom)
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

func require(check bool, msg string) {
	if !check {
		panic(msg)
	}
}

func mustGetCircle(id uint64) *Circle {
	c, ok := circles[id]
	if !ok {
		panic("circle not found")
	}
	return c
}
