// Package chitcircle is a rotating savings circle (a chit fund / ROSCA)
// that runs entirely inside one Gno realm.
//
// How it works:
//  1. A creator opens a circle: a fixed contribution per round and a
//     maximum number of members. The creator is member #1.
//  2. Friends join until the circle is full, or the creator starts it
//     early with at least 3 members. Join order is the payout order.
//  3. Every round, each member contributes exactly the fixed amount.
//     The moment the last contribution lands, the whole pot is paid
//     automatically to that round's member — no organiser holds funds.
//  4. After as many rounds as there are members, everyone has received
//     the pot once and the circle completes.
//
// Safety properties:
//   - Contributions are accepted only from a direct user call
//     (maketx call) with exactly the fixed amount attached, so the
//     OriginSend receipt check cannot be spoofed by an intermediary.
//   - A member can contribute at most once per round.
//   - If a round is not fully funded before its deadline, anyone can
//     expire it: every contribution of that round is refunded to its
//     contributor and the circle closes. Funds can never be locked
//     forever by a member who stops paying.
//   - The creator can cancel a circle that has not started yet; no
//     funds are held before the start, so nothing needs refunding.
package chitcircle

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

const (
	minMembers    = 3
	maxMembersCap = 20
	minRoundDays  = 1
	maxRoundDays  = 90
	maxNameLength = 48
	denom         = "ugnot"
	statusOpen    = "open"
	statusActive  = "active"
	statusDone    = "completed"
	statusCancel  = "cancelled"
	statusDefault = "defaulted"
)

type Circle struct {
	id           int
	name         string
	creator      address
	contribution int64 // ugnot per member per round
	maxMembers   int
	roundDays    int
	status       string
	members      []address
	round        int // 1-based current round, 0 before start
	paid         map[address]bool
	paidCount    int
	deadline     time.Time
	totalPaidOut int64
}

var (
	circles = make(map[int]*Circle)
	order   []int
	counter int
)

// CreateCircle opens a new circle. The caller becomes member #1 and
// will receive the first pot. contribution is in ugnot.
func CreateCircle(cur realm, name string, contribution int64, maxMembers int, roundDays int) int {
	caller := cur.Previous().Address()
	requireValidName(name)
	if contribution <= 0 {
		panic("contribution must be positive")
	}
	if maxMembers < minMembers || maxMembers > maxMembersCap {
		panic("members must be between 3 and 20")
	}
	if roundDays < minRoundDays || roundDays > maxRoundDays {
		panic("round days must be between 1 and 90")
	}
	counter++
	c := &Circle{
		id:           counter,
		name:         name,
		creator:      caller,
		contribution: contribution,
		maxMembers:   maxMembers,
		roundDays:    roundDays,
		status:       statusOpen,
		members:      []address{caller},
		paid:         make(map[address]bool),
	}
	circles[counter] = c
	order = append(order, counter)
	return counter
}

// JoinCircle adds the caller to an open circle. When the last seat is
// taken the circle starts automatically.
func JoinCircle(cur realm, id int) {
	c := mustGet(id)
	caller := cur.Previous().Address()
	if c.status != statusOpen {
		panic("circle is not open for joining")
	}
	if c.isMember(caller) {
		panic("already a member")
	}
	c.members = append(c.members, caller)
	if len(c.members) == c.maxMembers {
		c.start()
	}
}

// StartCircle lets the creator start early with at least 3 members.
func StartCircle(cur realm, id int) {
	c := mustGet(id)
	if cur.Previous().Address() != c.creator {
		panic("only the creator can start the circle")
	}
	if c.status != statusOpen {
		panic("circle is not open")
	}
	if len(c.members) < minMembers {
		panic("need at least 3 members to start")
	}
	c.start()
}

// CancelCircle lets the creator cancel a circle that has not started.
// No funds are held before the start, so nothing is refunded.
func CancelCircle(cur realm, id int) {
	c := mustGet(id)
	if cur.Previous().Address() != c.creator {
		panic("only the creator can cancel the circle")
	}
	if c.status != statusOpen {
		panic("only an open circle can be cancelled")
	}
	c.status = statusCancel
}

// Contribute pays the caller's fixed contribution for the current
// round. Attach exactly the contribution amount with -send. When the
// last member pays, the pot is sent to this round's member at once.
//
// Only a direct user call is accepted: unsafe.OriginSend() describes a
// real receipt at this realm only when the caller is a pure EOA, so
// IsUserCall and the exact-amount check are kept together as a pair.
func Contribute(cur realm, id int) {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	c := mustGet(id)
	caller := cur.Previous().Address()
	if c.status != statusActive {
		panic("circle is not active")
	}
	if !c.isMember(caller) {
		panic("not a member of this circle")
	}
	if c.paid[caller] {
		panic("already contributed this round")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent.AmountOf(denom) != c.contribution {
		panic("send exactly the fixed contribution in ugnot")
	}
	c.paid[caller] = true
	c.paidCount++
	if c.paidCount == len(c.members) {
		c.payout(cur)
	}
}

// ExpireRound closes a circle whose current round missed its deadline
// and refunds every contribution made in that round. Anyone may call
// it, so a member who stops paying can never lock the others' funds.
func ExpireRound(cur realm, id int) {
	c := mustGet(id)
	if c.status != statusActive {
		panic("circle is not active")
	}
	if !time.Now().After(c.deadline) {
		panic("round deadline has not passed")
	}
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmAddr := cur.Address()
	for _, m := range c.members {
		if c.paid[m] {
			banker_.SendCoins(realmAddr, m, chain.Coins{{Denom: denom, Amount: c.contribution}})
		}
	}
	c.paid = make(map[address]bool)
	c.paidCount = 0
	c.status = statusDefault
}

func (c *Circle) start() {
	c.status = statusActive
	c.round = 1
	c.deadline = time.Now().Add(time.Duration(c.roundDays) * 24 * time.Hour)
}

func (c *Circle) payout(cur realm) {
	recipient := c.members[c.round-1]
	pot := c.contribution * int64(len(c.members))
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(cur.Address(), recipient, chain.Coins{{Denom: denom, Amount: pot}})
	c.totalPaidOut += pot
	c.paid = make(map[address]bool)
	c.paidCount = 0
	if c.round == len(c.members) {
		c.status = statusDone
	} else {
		c.round++
		c.deadline = time.Now().Add(time.Duration(c.roundDays) * 24 * time.Hour)
	}
}

func (c *Circle) isMember(a address) bool {
	for _, m := range c.members {
		if m == a {
			return true
		}
	}
	return false
}

// Pot returns the amount paid out each round, in ugnot.
func (c *Circle) Pot() int64 {
	return c.contribution * int64(len(c.members))
}

func mustGet(id int) *Circle {
	c := circles[id]
	if c == nil {
		panic("unknown circle id")
	}
	return c
}

func requireValidName(name string) {
	if len(name) == 0 || len(name) > maxNameLength {
		panic("name must be 1-48 characters")
	}
	for _, r := range name {
		ok := (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') ||
			(r >= '0' && r <= '9') || r == ' ' || r == '-' || r == '_' || r == '.'
		if !ok {
			panic("name may only contain letters, digits, space, -, _ and .")
		}
	}
	if strings.TrimSpace(name) == "" {
		panic("name must not be blank")
	}
}

// Render shows the circle list, or one circle when path is its id.
// Names are charset-restricted at creation, so they are safe to print.
func Render(path string) string {
	if path != "" {
		id, err := strconv.Atoi(path)
		if err != nil || circles[id] == nil {
			return "# ChitCircle\n\nCircle not found.\n"
		}
		return circles[id].renderDetail()
	}
	var b strings.Builder
	b.WriteString("# ChitCircle — rotating savings circles on Gno.land\n\n")
	b.WriteString("A chit fund without an organiser: members contribute a fixed amount each round, ")
	b.WriteString("and the whole pot is paid automatically to one member per round, in join order.\n\n")
	if len(order) == 0 {
		b.WriteString("No circles yet. Create the first one with `CreateCircle`.\n")
		return b.String()
	}
	b.WriteString("## Circles\n\n")
	for _, id := range order {
		c := circles[id]
		b.WriteString("- [#" + strconv.Itoa(c.id) + " " + c.name + "](:" + strconv.Itoa(c.id) + ") — " +
			c.status + ", " + strconv.Itoa(len(c.members)) + "/" + strconv.Itoa(c.maxMembers) +
			" members, " + strconv.FormatInt(c.contribution, 10) + " ugnot/round, pot " +
			strconv.FormatInt(c.Pot(), 10) + " ugnot\n")
	}
	return b.String()
}

func (c *Circle) renderDetail() string {
	var b strings.Builder
	b.WriteString("# #" + strconv.Itoa(c.id) + " " + c.name + "\n\n")
	b.WriteString("- Status: **" + c.status + "**\n")
	b.WriteString("- Creator: `" + string(c.creator) + "`\n")
	b.WriteString("- Contribution: " + strconv.FormatInt(c.contribution, 10) + " ugnot per member per round\n")
	b.WriteString("- Pot each round: " + strconv.FormatInt(c.Pot(), 10) + " ugnot\n")
	b.WriteString("- Members: " + strconv.Itoa(len(c.members)) + " of " + strconv.Itoa(c.maxMembers) + " seats\n")
	if c.status == statusActive {
		b.WriteString("- Round: " + strconv.Itoa(c.round) + " of " + strconv.Itoa(len(c.members)) + "\n")
		b.WriteString("- This round's pot goes to: `" + string(c.members[c.round-1]) + "`\n")
		b.WriteString("- Contributed this round: " + strconv.Itoa(c.paidCount) + " of " + strconv.Itoa(len(c.members)) + "\n")
		b.WriteString("- Round deadline: " + c.deadline.Format(time.RFC3339) + "\n")
	}
	b.WriteString("- Total paid out so far: " + strconv.FormatInt(c.totalPaidOut, 10) + " ugnot\n\n")
	b.WriteString("## Members (payout order)\n\n")
	for i, m := range c.members {
		mark := ""
		if c.status == statusActive && c.paid[m] {
			mark = " — contributed this round"
		}
		b.WriteString(strconv.Itoa(i+1) + ". `" + string(m) + "`" + mark + "\n")
	}
	return b.String()
}
