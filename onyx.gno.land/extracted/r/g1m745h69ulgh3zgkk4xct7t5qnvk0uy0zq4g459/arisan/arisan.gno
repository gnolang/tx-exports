// Package arisan implements a rotating savings circle (ROSCA) on Gno.land.
//
// Arisan is the rotating savings tradition practiced across Indonesia:
// a fixed group contributes the same amount every round, and each round
// the whole pot goes to one member, in turn, until everyone has received
// it once. Offline it runs on trust in whoever holds the money. Here the
// realm holds it instead:
//
//  1. A creator opens a circle: contribution (ugnot), group size, and how
//     many days each round may take.
//  2. Members join until the circle is full. Join order is payout order,
//     fixed and public from the start — no draw, no keeper discretion.
//  3. The creator starts the circle. Every round, each member contributes
//     exactly the agreed amount with a real coin send. The moment the last
//     contribution lands, the pot pays out to that round's recipient in
//     the same transaction.
//  4. If a round misses its deadline (someone defaulted), anyone can
//     cancel the stalled circle and every contribution of the unfinished
//     round is refunded to its sender. Nobody's money stays locked.
//
// The realm never takes a fee and never pays out more than it received
// for the current round: pot == contribution * members, by construction.
package arisan

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"time"
)

const (
	minMembers      = 3
	maxMembers      = 12
	minRoundDays    = 1
	maxRoundDays    = 90
	maxContribution = 1000000000000 // 1,000,000 GNOT in ugnot; sanity cap
)

type state int

const (
	stateOpen state = iota
	stateActive
	stateCompleted
	stateCancelled
)

func (s state) String() string {
	switch s {
	case stateOpen:
		return "open"
	case stateActive:
		return "active"
	case stateCompleted:
		return "completed"
	case stateCancelled:
		return "cancelled"
	}
	return "unknown"
}

type circle struct {
	name         string
	creator      address
	contribution int64 // ugnot per member per round
	size         int
	roundDays    int
	members      []address // join order == payout order
	paid         []bool    // contributed in the current round
	received     []bool    // already got the pot in an earlier round
	round        int       // 1-based current round, 0 before start
	deadline     time.Time // current round must complete by this time
	status       state
	totalPaidOut int64 // ugnot paid to recipients so far
}

var circles []*circle

// CreateCircle opens a new circle and returns its ID (1-based).
// The creator is member #1 and therefore receives the first pot.
func CreateCircle(cur realm, name string, contribution int64, size int, roundDays int) int {
	require(validName(name), "name must be 3-40 chars: letters, digits, space, - or _")
	require(contribution > 0 && contribution <= maxContribution, "contribution out of range")
	require(size >= minMembers && size <= maxMembers, "size must be 3-12")
	require(roundDays >= minRoundDays && roundDays <= maxRoundDays, "roundDays must be 1-90")

	creator := cur.Previous().Address()
	c := &circle{
		name:         name,
		creator:      creator,
		contribution: contribution,
		size:         size,
		roundDays:    roundDays,
		members:      []address{creator},
		paid:         []bool{false},
		received:     []bool{false},
		status:       stateOpen,
	}
	circles = append(circles, c)
	return len(circles)
}

// JoinCircle adds the caller to an open circle that is not full yet.
func JoinCircle(cur realm, id int) {
	c := mustGet(id)
	require(c.status == stateOpen, "circle is not open")
	require(len(c.members) < c.size, "circle is full")
	caller := cur.Previous().Address()
	require(c.memberIndex(caller) < 0, "already a member")
	c.members = append(c.members, caller)
	c.paid = append(c.paid, false)
	c.received = append(c.received, false)
}

// LeaveCircle removes the caller from an open circle. The creator cannot
// leave; they cancel the circle instead.
func LeaveCircle(cur realm, id int) {
	c := mustGet(id)
	require(c.status == stateOpen, "circle is not open")
	caller := cur.Previous().Address()
	require(caller != c.creator, "creator cannot leave; cancel instead")
	i := c.memberIndex(caller)
	require(i >= 0, "not a member")
	c.members = append(c.members[:i], c.members[i+1:]...)
	c.paid = append(c.paid[:i], c.paid[i+1:]...)
	c.received = append(c.received[:i], c.received[i+1:]...)
}

// CancelCircle closes an open (not yet started) circle. Creator only.
// No coins are held before start, so nothing needs refunding.
func CancelCircle(cur realm, id int) {
	c := mustGet(id)
	require(c.status == stateOpen, "circle is not open")
	require(cur.Previous().Address() == c.creator, "only the creator can cancel")
	c.status = stateCancelled
}

// StartCircle begins round 1. Creator only, circle must be full.
func StartCircle(cur realm, id int) {
	c := mustGet(id)
	require(c.status == stateOpen, "circle is not open")
	require(cur.Previous().Address() == c.creator, "only the creator can start")
	require(len(c.members) == c.size, "circle is not full yet")
	c.status = stateActive
	c.round = 1
	c.deadline = time.Now().Add(time.Duration(c.roundDays) * 24 * time.Hour)
}

// Contribute pays the caller's share for the current round.
// Send exactly the circle's contribution in ugnot with the call
// (gnokey: -send <amount>ugnot). When the last member pays, the pot is
// sent to this round's recipient in the same transaction.
//
// Only direct user calls are accepted: unsafe.OriginSend() describes a
// real receipt at this realm only for a pure EOA caller. An intermediate
// realm or `maketx run` ephemeral realm could otherwise attach -send,
// spend the envelope elsewhere, and have this function mark a phantom
// contribution as paid.
func Contribute(cur realm, id int) {
	require(cur.Previous().IsUserCall(), "only user-call (maketx call) accepted")
	c := mustGet(id)
	require(c.status == stateActive, "circle is not active")
	require(!time.Now().After(c.deadline), "round deadline passed; cancel the stalled circle")
	caller := cur.Previous().Address()
	i := c.memberIndex(caller)
	require(i >= 0, "not a member")
	require(!c.paid[i], "already contributed this round")

	sent := unsafe.OriginSend()
	require(len(sent) == 1 && sent[0].Denom == "ugnot" && sent[0].Amount == c.contribution,
		"send exactly the contribution in ugnot")

	c.paid[i] = true
	if c.paidCount() == c.size {
		c.settleRound(cur)
	}
}

// CancelStalled refunds an active circle whose current round missed its
// deadline. Anyone may call it. Every contribution of the unfinished
// round goes back to its sender; completed rounds are untouched.
func CancelStalled(cur realm, id int) {
	c := mustGet(id)
	require(c.status == stateActive, "circle is not active")
	require(time.Now().After(c.deadline), "round deadline has not passed")
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	for i, m := range c.members {
		if c.paid[i] {
			b.SendCoins(cur.Address(), m, chain.NewCoins(chain.NewCoin("ugnot", c.contribution)))
			c.paid[i] = false
		}
	}
	c.status = stateCancelled
}

// settleRound pays the pot to this round's recipient and advances.
func (c *circle) settleRound(cur realm) {
	recipientIdx := c.round - 1 // join order == payout order
	recipient := c.members[recipientIdx]
	pot := c.contribution * int64(c.size)
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), recipient, chain.NewCoins(chain.NewCoin("ugnot", pot)))
	c.received[recipientIdx] = true
	c.totalPaidOut += pot
	for i := range c.paid {
		c.paid[i] = false
	}
	if c.round == c.size {
		c.status = stateCompleted
	} else {
		c.round++
		c.deadline = time.Now().Add(time.Duration(c.roundDays) * 24 * time.Hour)
	}
}

func (c *circle) memberIndex(addr address) int {
	for i, m := range c.members {
		if m == addr {
			return i
		}
	}
	return -1
}

func (c *circle) paidCount() int {
	n := 0
	for _, p := range c.paid {
		if p {
			n++
		}
	}
	return n
}

// CircleCount returns how many circles have ever been created.
func CircleCount() int {
	return len(circles)
}

// Render shows all circles, or one circle when path is its ID.
// Circle names are charset-validated at creation, so they are safe to
// embed in markdown as-is.
func Render(path string) string {
	if path == "" {
		out := "# Arisan — rotating savings circles\n\n"
		out += "Everyone contributes the same amount each round; each round the whole pot goes to one member, in join order, until everyone has received it once.\n\n"
		if len(circles) == 0 {
			out += "No circles yet. Create one with `CreateCircle`.\n"
			return out
		}
		for i, c := range circles {
			out += "- #" + strconv.Itoa(i+1) + " **" + c.name + "** — " + c.status.String() +
				", " + strconv.Itoa(len(c.members)) + "/" + strconv.Itoa(c.size) + " members" +
				", " + strconv.FormatInt(c.contribution, 10) + "ugnot/round\n"
		}
		return out
	}
	id, err := strconv.Atoi(path)
	if err != nil || id < 1 || id > len(circles) {
		return "404: unknown circle"
	}
	return circles[id-1].describe(id)
}

func (c *circle) describe(id int) string {
	out := "# Circle #" + strconv.Itoa(id) + ": " + c.name + "\n\n"
	out += "- status: " + c.status.String() + "\n"
	out += "- creator: " + string(c.creator) + "\n"
	out += "- contribution: " + strconv.FormatInt(c.contribution, 10) + "ugnot per member per round\n"
	out += "- pot per round: " + strconv.FormatInt(c.contribution*int64(c.size), 10) + "ugnot\n"
	out += "- members: " + strconv.Itoa(len(c.members)) + "/" + strconv.Itoa(c.size) + "\n"
	out += "- total paid out: " + strconv.FormatInt(c.totalPaidOut, 10) + "ugnot\n"
	if c.status == stateActive {
		out += "- round: " + strconv.Itoa(c.round) + "/" + strconv.Itoa(c.size) +
			" (recipient: " + string(c.members[c.round-1]) + ")\n"
		out += "- contributed this round: " + strconv.Itoa(c.paidCount()) + "/" + strconv.Itoa(c.size) + "\n"
		out += "- round deadline: " + c.deadline.Format("2006-01-02 15:04 UTC") + "\n"
	}
	out += "\n| # | member | contributed this round | received pot |\n|---|---|---|---|\n"
	for i, m := range c.members {
		out += "| " + strconv.Itoa(i+1) + " | " + string(m) + " | " + yesNo(c.paid[i]) + " | " + yesNo(c.received[i]) + " |\n"
	}
	return out
}

func yesNo(b bool) string {
	if b {
		return "yes"
	}
	return "no"
}

func validName(name string) bool {
	if len(name) < 3 || len(name) > 40 {
		return false
	}
	for i := 0; i < len(name); i++ {
		ch := name[i]
		ok := (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') ||
			(ch >= '0' && ch <= '9') || ch == ' ' || ch == '-' || ch == '_'
		if !ok {
			return false
		}
	}
	return true
}

func mustGet(id int) *circle {
	require(id >= 1 && id <= len(circles), "unknown circle ID")
	return circles[id-1]
}

func require(check bool, msg string) {
	if !check {
		panic(msg)
	}
}
