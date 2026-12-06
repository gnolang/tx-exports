// Package iwora is a rotating savings circle (ajo / esusu / ROSCA)
// as a Gno.land realm.
//
// A creator opens a circle with a fixed contribution (ugnot) and a fixed
// number of members. Members join in order; join order IS the payout
// order, and it is locked once the circle is full. Every round, each
// member contributes exactly the fixed amount. When the round is fully
// paid, Payout releases the whole pot to the member whose turn the
// rotation names — and to nobody else. The realm holds the pot in the
// meantime, so no collector can run away with it.
//
// Caller identity always comes from cur.Previous().Address(), never
// from a parameter. The contribution amount is read from
// unsafe.OriginSend(), never from a parameter, so it cannot be faked.
// All state changes happen before coins move (checks-effects-
// interactions).
package iwora

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
)

// DenomUgnot is the native coin denomination (1 GNOT = 1_000_000 ugnot).
const DenomUgnot = "ugnot"

// RealmPath is this realm's deployed package path on the Onyx
// testnet (address-based, under the deployer account). Keep
// gnomod.toml in sync — Payout derives the realm's own bank address
// from it.
const RealmPath = "gno.land/r/g1v455vl5wghnj96cpzfp43fz5t6hjpuyeflqsf8/iwora"

const (
	StatusForming   = "forming"   // collecting members
	StatusActive    = "active"    // full; rounds in progress
	StatusCompleted = "completed" // every member has received the pot
)

const (
	MinMembers       = 2
	MaxMembers       = 12
	MaxNameLen       = 48
	MinContribution  = int64(1_000)         // 0.001 GNOT
	MaxContribution  = int64(100_000_000_000) // 100,000 GNOT
)

// PayoutRecord is one settled round: who received the pot, and how much.
type PayoutRecord struct {
	Round  int
	To     address
	Amount int64
}

// Circle is one savings circle.
type Circle struct {
	ID           int
	Name         string
	Creator      address
	Contribution int64 // ugnot, fixed per round
	Size         int   // member count
	Members      []address
	Round        int // 0-based current round; == Size when completed
	PaidRound    []bool
	Payouts      []PayoutRecord
	Status       string
}

var (
	circles []*Circle
)

func getCircle(id int) *Circle {
	if id < 1 || id > len(circles) {
		panic("iwora: circle does not exist")
	}
	return circles[id-1]
}

func memberIndex(c *Circle, a address) int {
	for i, m := range c.Members {
		if m == a {
			return i
		}
	}
	return -1
}

func caller(cur realm) address {
	return cur.Previous().Address()
}

// CreateCircle opens a new circle and joins the creator as member #1
// (first in the payout order). contribution is in ugnot.
func CreateCircle(cur realm, name string, contribution int64, size int) int {
	if len(name) == 0 || len(name) > MaxNameLen {
		panic("iwora: name must be 1-48 characters")
	}
	if contribution < MinContribution || contribution > MaxContribution {
		panic("iwora: contribution out of range")
	}
	if size < MinMembers || size > MaxMembers {
		panic("iwora: member count must be 2-12")
	}
	creator := caller(cur)
	c := &Circle{
		ID:           len(circles) + 1,
		Name:         name,
		Creator:      creator,
		Contribution: contribution,
		Size:         size,
		Members:      []address{creator},
		PaidRound:    make([]bool, size),
		Status:       StatusForming,
	}
	circles = append(circles, c)
	return c.ID
}

// JoinCircle adds the caller to a forming circle. Join order is the
// payout order. When the last seat fills, the circle becomes active.
func JoinCircle(cur realm, id int) {
	c := getCircle(id)
	if c.Status != StatusForming {
		panic("iwora: circle is not forming")
	}
	a := caller(cur)
	if memberIndex(c, a) >= 0 {
		panic("iwora: already a member")
	}
	if len(c.Members) >= c.Size {
		panic("iwora: circle is full")
	}
	c.Members = append(c.Members, a)
	if len(c.Members) == c.Size {
		c.Status = StatusActive
	}
}

// Contribute pays the caller's fixed contribution for the current
// round. The exact amount must be attached to the call
// (-send <contribution>ugnot); it is read from OriginSend.
func Contribute(cur realm, id int) {
	c := getCircle(id)
	if c.Status != StatusActive {
		panic("iwora: circle is not active")
	}
	if !cur.Previous().IsUserCall() {
		panic("iwora: must be called directly by a user")
	}
	a := caller(cur)
	idx := memberIndex(c, a)
	if idx < 0 {
		panic("iwora: not a member of this circle")
	}
	if c.PaidRound[idx] {
		panic("iwora: already contributed this round")
	}
	sent := unsafe.OriginSend()
	amount := sent.AmountOf(DenomUgnot)
	if amount != c.Contribution {
		panic("iwora: must send exactly the fixed contribution")
	}
	c.PaidRound[idx] = true
}

// Payout releases the current round's pot to the member whose turn it
// is. Anyone may call it, but the pot can only go to Members[Round],
// and only once every member has contributed this round.
func Payout(cur realm, id int) {
	c := getCircle(id)
	if c.Status != StatusActive {
		panic("iwora: circle is not active")
	}
	for i := 0; i < c.Size; i++ {
		if !c.PaidRound[i] {
			panic("iwora: round is not fully paid yet")
		}
	}
	recipient := c.Members[c.Round]
	pot := c.Contribution * int64(c.Size)

	// Effects first.
	c.Payouts = append(c.Payouts, PayoutRecord{Round: c.Round, To: recipient, Amount: pot})
	for i := range c.PaidRound {
		c.PaidRound[i] = false
	}
	c.Round++
	if c.Round == c.Size {
		c.Status = StatusCompleted
	}

	// Interaction last: move the pot from the realm to the recipient.
	coins := chain.NewCoins(chain.NewCoin(DenomUgnot, pot))
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(chain.PackageAddress(RealmPath), recipient, coins)
}

// CircleCount returns how many circles were ever created.
func CircleCount() int {
	return len(circles)
}

// GetCircle returns a value copy of a circle's public state.
func GetCircle(id int) Circle {
	c := getCircle(id)
	out := *c
	out.Members = append([]address{}, c.Members...)
	out.PaidRound = append([]bool{}, c.PaidRound...)
	out.Payouts = append([]PayoutRecord{}, c.Payouts...)
	return out
}

// TurnMember returns the address whose payout turn the current round is.
func TurnMember(id int) address {
	c := getCircle(id)
	if c.Status != StatusActive {
		panic("iwora: circle is not active")
	}
	return c.Members[c.Round]
}

// u64 formats an int64 for Render output.
func u64(n int64) string {
	return strconv.FormatInt(n, 10)
}
