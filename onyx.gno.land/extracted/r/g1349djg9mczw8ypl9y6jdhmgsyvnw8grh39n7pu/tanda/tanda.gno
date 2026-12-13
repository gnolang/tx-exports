// Package tanda is a rotating savings circle on Gno.land.
//
// A tanda (also a ROSCA, a "gye", a stokvel or a chit fund) is the oldest
// savings product there is: a fixed group puts the same amount in every round
// and one member takes the whole pot, in an order fixed when the circle starts.
// This realm puts that contract on chain so the order, every payment, every
// missed round and every payout are public and cannot be edited afterwards.
//
// The realm is not a custodian. A payment lands, and the moment the last member
// of the round has paid, the whole pot leaves in the same transaction. Between
// rounds the realm holds nothing; during a round it holds only that round's
// contributions, and the round closes on its deadline whether or not everyone
// paid, so nothing can be locked by one silent member.
package tanda

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

const (
	// Denom is the only coin a circle takes.
	Denom = "ugnot"

	// MaxCircles keeps the list bounded so rendering stays cheap forever.
	MaxCircles = 200

	MinMembers = 2
	MaxMembers = 10

	// MaxNameLen keeps a circle name on one markdown line.
	MaxNameLen = 60

	MinIntervalSeconds = 60
	MaxIntervalSeconds = 60 * 60 * 24 * 30
)

// Receipt is one round's payout, kept forever.
type Receipt struct {
	Round  int
	To     address
	Amount int64 // what actually left the realm
	Full   int64 // what a round pays when every active member pays
	At     time.Time
}

// Miss is one member missing one round's deadline.
type Miss struct {
	Round int
	Who   address
	At    time.Time
}

// Circle is one rotating savings circle.
type Circle struct {
	ID              int
	Name            string
	Amount          int64     // per member per round
	Members         []address // payout order, fixed at creation
	Paid            []bool    // parallel to Members, reset every round
	Defaulted       []bool    // parallel to Members, never cleared
	Round           int       // index into Members of the member being paid now
	IntervalSeconds int64
	Deadline        time.Time
	Collected       int64 // contributions of the round in progress
	Finished        bool
	Receipts        []Receipt
	Misses          []Miss
}

var circles []*Circle

// assertUserCall rejects a call that did not come straight from a user account,
// so an intermediary realm cannot act with its own identity.
func assertUserCall(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("invalid non-user call")
	}
}

// Create opens a circle. members is a comma separated list in payout order and
// the caller must be one of them, so a circle cannot be opened with strangers
// standing in for the person who profits from it.
func Create(cur realm, name string, amount int64, members string, intervalSeconds int64) int {
	assertUserCall(cur)
	creator := cur.Previous().Address()
	parsed, cleanName := checkCreate(creator, name, amount, members, intervalSeconds, len(circles))

	now := time.Now()
	c := &Circle{
		ID:              len(circles) + 1,
		Name:            cleanName,
		Amount:          amount,
		Members:         parsed,
		Paid:            make([]bool, len(parsed)),
		Defaulted:       make([]bool, len(parsed)),
		IntervalSeconds: intervalSeconds,
		Deadline:        now.Add(time.Duration(intervalSeconds) * time.Second),
	}
	circles = append(circles, c)
	return c.ID
}

// Contribute pays this round's amount. When the last active member pays, the
// pot is sent to the round's member in this same transaction.
func Contribute(cur realm, id int) {
	assertUserCall(cur)
	c := getCircle(id)
	amount := unsafe.OriginSend().AmountOf(Denom)
	to, pot, settled := contribute(c, cur.Previous().Address(), amount, time.Now())
	if settled && pot > 0 {
		payOut(cur, to, pot)
	}
}

// MarkDefault records that a member did not pay a round whose deadline passed.
// Any user may record it: the record is public evidence, not a punishment the
// other members have to be trusted to apply.
func MarkDefault(cur realm, id int, member string) {
	assertUserCall(cur)
	c := getCircle(id)
	who := parseAddress(member, "member")
	to, pot, settled := markDefault(c, who, time.Now())
	if settled && pot > 0 {
		payOut(cur, to, pot)
	}
}

// CloseRound ends a round whose deadline has passed, without waiting for a
// member to report a default. Every member who did not pay is recorded, and the
// pot collected so far goes to the round's member. Anyone may call it.
func CloseRound(cur realm, id int) {
	assertUserCall(cur)
	c := getCircle(id)
	to, pot, settled := closeLate(c, time.Now())
	if settled && pot > 0 {
		payOut(cur, to, pot)
	}
}

// checkCreate holds every rule Create enforces, so a failure can be tested
// without a chain frame.
func checkCreate(creator address, name string, amount int64, members string, intervalSeconds int64, soFar int) ([]address, string) {
	if soFar >= MaxCircles {
		panic("this realm holds too many circles")
	}
	if amount <= 0 {
		panic("set the amount each member pays every round")
	}
	if intervalSeconds < MinIntervalSeconds {
		panic("a round must last at least " + strconv.FormatInt(MinIntervalSeconds, 10) + " seconds")
	}
	if intervalSeconds > MaxIntervalSeconds {
		panic("a round cannot last more than 30 days")
	}
	clean := cleanLine(name, MaxNameLen)
	if clean == "" {
		panic("give the circle a name")
	}
	raw := strings.Split(members, ",")
	parsed := make([]address, 0, len(raw))
	for _, part := range raw {
		s := strings.TrimSpace(part)
		if s == "" {
			continue
		}
		addr := address(s)
		if !addr.IsValid() {
			panic("invalid member address: " + s)
		}
		for _, seen := range parsed {
			if seen == addr {
				panic("a member appears twice: " + s)
			}
		}
		parsed = append(parsed, addr)
	}
	if len(parsed) < MinMembers {
		panic("a circle needs at least two members")
	}
	if len(parsed) > MaxMembers {
		panic("a circle holds at most ten members")
	}
	found := false
	for _, m := range parsed {
		if m == creator {
			found = true
		}
	}
	if !found {
		panic("the creator must be one of the members")
	}
	return parsed, clean
}

// contribute records one member's payment. It returns the payout the caller
// must send when the round closed.
func contribute(c *Circle, who address, amount int64, now time.Time) (address, int64, bool) {
	i := indexOf(c, who)
	if i < 0 {
		panic("this address is not a member of the circle")
	}
	if c.Finished {
		panic("this circle has finished")
	}
	if c.Defaulted[i] {
		panic("this member defaulted and is out of the circle")
	}
	if c.Paid[i] {
		panic("this member has already paid this round")
	}
	if amount != c.Amount {
		panic("pay exactly " + strconv.FormatInt(c.Amount, 10) + " " + Denom)
	}
	c.Paid[i] = true
	c.Collected += amount
	if allActivePaid(c) {
		return settle(c, now)
	}
	return address(""), 0, false
}

// markDefault records a missed round after its deadline and closes the round if
// that was the last unpaid member.
func markDefault(c *Circle, who address, now time.Time) (address, int64, bool) {
	i := indexOf(c, who)
	if i < 0 {
		panic("this address is not a member of the circle")
	}
	if c.Finished {
		panic("this circle has finished")
	}
	if c.Defaulted[i] {
		panic("this member is already recorded as defaulted")
	}
	if c.Paid[i] {
		panic("this member paid this round, so there is nothing to record")
	}
	if now.Before(c.Deadline) {
		panic("the round is not over yet")
	}
	r := recipientIndex(c)
	recordMiss(c, i, now)
	if allActivePaid(c) || i == r {
		// When the member whose turn it is drops out, the round closes at once
		// and pays her what was collected: her turn is not held hostage by a
		// circle she has already left.
		return settleTo(c, r, now)
	}
	return address(""), 0, false
}

// closeLate ends an expired round by recording every member who did not pay.
func closeLate(c *Circle, now time.Time) (address, int64, bool) {
	if c.Finished {
		panic("this circle has finished")
	}
	if now.Before(c.Deadline) {
		panic("the round is not over yet")
	}
	r := recipientIndex(c)
	for i := range c.Members {
		if i == r || c.Defaulted[i] || c.Paid[i] {
			continue
		}
		recordMiss(c, i, now)
	}
	if r < 0 {
		return settleTo(c, r, now)
	}
	if !c.Paid[r] {
		// She missed her own round: still paid what was collected, and out of
		// the circle from the next one.
		recordMiss(c, r, now)
	}
	return settleTo(c, r, now)
}

// settle pays the current round's member and advances the circle. It runs only
// when every active member has paid or the round's deadline has passed, so a
// single silent member cannot hold the pot.
func settle(c *Circle, now time.Time) (address, int64, bool) {
	return settleTo(c, recipientIndex(c), now)
}

// settleTo pays the round's member and advances the circle. The recipient is
// passed in because a member who drops out of her own round is recorded before
// the payout and would otherwise be skipped by recipientIndex.
func settleTo(c *Circle, r int, now time.Time) (address, int64, bool) {
	if r < 0 {
		c.Finished = true
		c.Collected = 0
		resetPaid(c)
		return address(""), 0, false
	}
	to := c.Members[r]
	amount := c.Collected
	full := c.Amount * int64(len(c.Members)) // what a full circle pays in one round

	c.Receipts = append(c.Receipts, Receipt{
		Round:  c.Round,
		To:     to,
		Amount: amount,
		Full:   full,
		At:     now,
	})
	c.Collected = 0
	resetPaid(c)
	c.Round = r + 1
	c.Deadline = now.Add(time.Duration(c.IntervalSeconds) * time.Second)
	if recipientIndex(c) < 0 {
		c.Finished = true
	}
	return to, amount, true
}

func recordMiss(c *Circle, i int, now time.Time) {
	c.Defaulted[i] = true
	c.Misses = append(c.Misses, Miss{Round: c.Round, Who: c.Members[i], At: now})
}

func resetPaid(c *Circle) {
	for i := range c.Paid {
		c.Paid[i] = false
	}
}

// recipientIndex is the next member in line who is still in the circle.
func recipientIndex(c *Circle) int {
	for i := c.Round; i < len(c.Members); i++ {
		if !c.Defaulted[i] {
			return i
		}
	}
	return -1
}

func activeCount(c *Circle) int {
	n := 0
	for i := range c.Members {
		if !c.Defaulted[i] {
			n++
		}
	}
	return n
}

func allActivePaid(c *Circle) bool {
	for i := range c.Members {
		if !c.Defaulted[i] && !c.Paid[i] {
			return false
		}
	}
	return true
}

func indexOf(c *Circle, who address) int {
	for i, m := range c.Members {
		if m == who {
			return i
		}
	}
	return -1
}

func payOut(cur realm, to address, amount int64) {
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(
		cur.Address(),
		to,
		chain.Coins{chain.NewCoin(Denom, amount)},
	)
}

func getCircle(id int) *Circle {
	if id < 1 || id > len(circles) {
		panic("no such circle")
	}
	return circles[id-1]
}

// CircleCount is the number of circles ever opened.
func CircleCount() int { return len(circles) }

func parseAddress(raw string, label string) address {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		panic(label + " address is required")
	}
	addr := address(raw)
	if !addr.IsValid() {
		panic("invalid " + label + " address")
	}
	return addr
}

// cleanLine keeps user text inside one markdown table cell.
func cleanLine(s string, max int) string {
	s = strings.ReplaceAll(s, "\t", " ")
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.ReplaceAll(s, "\r", " ")
	s = strings.ReplaceAll(s, "|", "/")
	s = strings.ReplaceAll(s, "<", "(")
	s = strings.ReplaceAll(s, ">", ")")
	s = strings.TrimSpace(s)
	for strings.Contains(s, "  ") {
		s = strings.ReplaceAll(s, "  ", " ")
	}
	if len(s) > max {
		s = s[:max]
	}
	return s
}
