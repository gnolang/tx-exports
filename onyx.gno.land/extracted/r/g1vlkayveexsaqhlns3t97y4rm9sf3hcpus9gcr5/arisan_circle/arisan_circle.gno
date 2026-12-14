// Package arisan_circle implements Arisan Circle: a trustless rotating
// savings circle (ROSCA) on Gno.land.
//
// "Arisan" is a centuries-old Indonesian community savings tradition: a
// group of friends, neighbours, or co-workers each contribute the same
// amount every round, and in each round one member takes home the whole
// pot. The rotation continues until every member has received the pot
// exactly once. Traditionally a trusted organiser holds the cash and
// keeps the notebook. Arisan Circle replaces both with a realm:
//
//   - The pot is escrowed by the realm itself, never by a person.
//   - The payout order is fixed at start (join order) and public.
//   - A pot can only be claimed when every member has contributed
//     for that round, and only by that round's recipient.
//   - Every contribution, pot, and finished circle feeds a public
//     on-chain reputation table, so reliable members are visible.
//
// All amounts are integer ugnot (1 GNOT = 1_000_000 ugnot). There are
// no fees, no interest, and no randomness: everyone contributes the
// same total and receives the same pot, exactly like a paper arisan.
//
// Security notes (following the Gno security guide / effective-gno
// "Verifying inbound Coin payments"):
//   - Fund-moving calls require a direct user call
//     (cur.Previous().IsUserCall()) paired with an exact
//     unsafe.OriginSend() amount check, so an intermediate realm
//     cannot fake a contribution.
//   - Non-payable calls reject attached coins, so nobody can lock
//     funds in the realm by mistake.
//   - Payouts use a fresh BankerTypeRealmSend banker per call and
//     update all accounting state before sending.
package arisan_circle

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

const denom = "ugnot"

// Circle is one rotating savings group.
type Circle struct {
	ID           int64
	Name         string
	Creator      address
	Contribution int64 // ugnot per member per round
	Seats        int   // maximum members
	Members      []address
	Started      bool
	Finished     bool
	Cancelled    bool
	Round        int       // current round, 1-based once started
	Paid         []address // members who contributed this round
	PotsPaid     int
	CreatedAt    int64
}

// Stat is a member's public reputation record.
type Stat struct {
	Addr          address
	Contributions int
	Pots          int
	CirclesDone   int
}

var (
	circles []*Circle
	stats   []*Stat
	nextID  int64 = 1
	held    int64 // ugnot currently escrowed across all circles
)

// --- guards ---------------------------------------------------------------

func mustUserCall(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("arisan: call directly from a wallet (gnokey maketx call / Adena), not via another realm")
	}
	return prev.Address()
}

func noCoins(cur realm) {
	if cur.Previous().IsUserCall() && len(unsafe.OriginSend()) > 0 {
		panic("arisan: this call takes no coins; do not attach -send")
	}
}

// sentExactUgnot returns the attached ugnot, panicking unless it is
// exactly want ugnot and nothing else. Only valid after mustUserCall.
func sentExactUgnot(want int64) {
	sent := unsafe.OriginSend()
	for _, coin := range sent {
		if coin.Denom != denom {
			panic("arisan: only ugnot is accepted")
		}
	}
	if got := sent.AmountOf(denom); got != want {
		panic("arisan: send exactly " + strconv.FormatInt(want, 10) + "ugnot, got " + strconv.FormatInt(got, 10) + "ugnot")
	}
}

func sendCoins(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(denom, amount)))
}

// --- helpers --------------------------------------------------------------

func findCircle(id int64) *Circle {
	for _, c := range circles {
		if c.ID == id {
			return c
		}
	}
	panic("arisan: circle not found")
}

func isMember(c *Circle, who address) bool {
	for _, m := range c.Members {
		if m == who {
			return true
		}
	}
	return false
}

func hasPaid(c *Circle, who address) bool {
	for _, m := range c.Paid {
		if m == who {
			return true
		}
	}
	return false
}

func statFor(who address) *Stat {
	for _, s := range stats {
		if s.Addr == who {
			return s
		}
	}
	s := &Stat{Addr: who}
	stats = append(stats, s)
	return s
}

// Pot returns the payout for one round of circle c.
func (c *Circle) Pot() int64 {
	return c.Contribution * int64(len(c.Members))
}

// Recipient returns whose turn it is to receive the pot this round.
func (c *Circle) Recipient() address {
	if !c.Started || c.Finished || c.Round < 1 || c.Round > len(c.Members) {
		return address("")
	}
	return c.Members[c.Round-1]
}

func (c *Circle) status() string {
	switch {
	case c.Cancelled:
		return "cancelled"
	case c.Finished:
		return "finished"
	case c.Started:
		return "running"
	default:
		return "open for members"
	}
}

// --- write API ------------------------------------------------------------

// CreateCircle opens a new arisan. The creator takes the first seat
// (and therefore receives the first pot, as in many paper arisan
// where the organiser goes first). contribution is ugnot per member
// per round; seats is the maximum number of members (3-50).
func CreateCircle(cur realm, name string, contribution int64, seats int) int64 {
	who := mustUserCall(cur)
	noCoins(cur)
	name = strings.TrimSpace(name)
	if len(name) == 0 || len(name) > 64 {
		panic("arisan: name must be 1-64 characters")
	}
	// Names are rendered as markdown on gnoweb; reject markdown/control
	// characters so a circle name cannot inject links or markup.
	if strings.ContainsAny(name, "[]()<>#*|\\\n\r") || strings.Contains(name, "`") {
		panic("arisan: name contains forbidden characters")
	}
	if contribution <= 0 {
		panic("arisan: contribution must be positive ugnot")
	}
	if seats < 3 || seats > 50 {
		panic("arisan: seats must be between 3 and 50")
	}
	c := &Circle{
		ID:           nextID,
		Name:         name,
		Creator:      who,
		Contribution: contribution,
		Seats:        seats,
		Members:      []address{who},
		CreatedAt:    time.Now().Unix(),
	}
	nextID++
	circles = append(circles, c)
	chain.Emit("CircleCreated", "id", strconv.FormatInt(c.ID, 10), "creator", who.String())
	return c.ID
}

// Join takes a seat in an open circle. Join order is payout order.
func Join(cur realm, id int64) {
	who := mustUserCall(cur)
	noCoins(cur)
	c := findCircle(id)
	if c.Started || c.Cancelled || c.Finished {
		panic("arisan: circle is not open for members")
	}
	if isMember(c, who) {
		panic("arisan: already a member")
	}
	if len(c.Members) >= c.Seats {
		panic("arisan: circle is full")
	}
	c.Members = append(c.Members, who)
	chain.Emit("MemberJoined", "id", strconv.FormatInt(id, 10), "member", who.String())
}

// Leave gives up a seat before the circle starts. The creator cannot
// leave; they cancel instead.
func Leave(cur realm, id int64) {
	who := mustUserCall(cur)
	noCoins(cur)
	c := findCircle(id)
	if c.Started || c.Cancelled {
		panic("arisan: cannot leave after start")
	}
	if who == c.Creator {
		panic("arisan: creator cancels instead of leaving")
	}
	for i, m := range c.Members {
		if m == who {
			c.Members = append(c.Members[:i], c.Members[i+1:]...)
			chain.Emit("MemberLeft", "id", strconv.FormatInt(id, 10), "member", who.String())
			return
		}
	}
	panic("arisan: not a member")
}

// Cancel closes an unstarted circle. No funds are held before start,
// so there is nothing to refund.
func Cancel(cur realm, id int64) {
	who := mustUserCall(cur)
	noCoins(cur)
	c := findCircle(id)
	if who != c.Creator {
		panic("arisan: only the creator can cancel")
	}
	if c.Started {
		panic("arisan: cannot cancel after start")
	}
	c.Cancelled = true
	chain.Emit("CircleCancelled", "id", strconv.FormatInt(id, 10))
}

// Start locks the member list and begins round 1. Needs at least
// 3 members; the creator may start before every seat is filled.
func Start(cur realm, id int64) {
	who := mustUserCall(cur)
	noCoins(cur)
	c := findCircle(id)
	if who != c.Creator {
		panic("arisan: only the creator can start")
	}
	if c.Started || c.Cancelled {
		panic("arisan: circle already started or cancelled")
	}
	if len(c.Members) < 3 {
		panic("arisan: need at least 3 members to start")
	}
	c.Started = true
	c.Round = 1
	chain.Emit("CircleStarted", "id", strconv.FormatInt(id, 10), "members", strconv.Itoa(len(c.Members)))
}

// Contribute pays this round's share. Attach exactly the circle's
// contribution with -send, e.g. -send 1000000ugnot for 1 GNOT.
func Contribute(cur realm, id int64) {
	who := mustUserCall(cur)
	c := findCircle(id)
	if !c.Started || c.Finished || c.Cancelled {
		panic("arisan: circle is not running")
	}
	if !isMember(c, who) {
		panic("arisan: not a member of this circle")
	}
	if hasPaid(c, who) {
		panic("arisan: already contributed this round")
	}
	sentExactUgnot(c.Contribution)
	c.Paid = append(c.Paid, who)
	held += c.Contribution
	statFor(who).Contributions++
	chain.Emit("Contribution", "id", strconv.FormatInt(id, 10),
		"round", strconv.Itoa(c.Round), "member", who.String())
}

// ClaimPot pays the full pot to this round's recipient once every
// member has contributed, then advances the rotation. Only the
// recipient may claim. After the last member's pot, the circle is
// finished and every member's reputation records a completed circle.
func ClaimPot(cur realm, id int64) int64 {
	who := mustUserCall(cur)
	noCoins(cur)
	c := findCircle(id)
	if !c.Started || c.Finished || c.Cancelled {
		panic("arisan: circle is not running")
	}
	if who != c.Recipient() {
		panic("arisan: it is not your turn for the pot")
	}
	if len(c.Paid) != len(c.Members) {
		panic("arisan: waiting for all members to contribute (" +
			strconv.Itoa(len(c.Paid)) + "/" + strconv.Itoa(len(c.Members)) + " paid)")
	}
	pot := c.Pot()
	// Accounting first, then send.
	c.Paid = nil
	c.PotsPaid++
	held -= pot
	statFor(who).Pots++
	finished := c.Round == len(c.Members)
	if finished {
		c.Finished = true
		for _, m := range c.Members {
			statFor(m).CirclesDone++
		}
	} else {
		c.Round++
	}
	sendCoins(cur, who, pot)
	chain.Emit("PotClaimed", "id", strconv.FormatInt(id, 10),
		"recipient", who.String(), "pot", strconv.FormatInt(pot, 10))
	if finished {
		chain.Emit("CircleFinished", "id", strconv.FormatInt(id, 10))
	}
	return pot
}

// --- read API -------------------------------------------------------------

// CircleCount returns how many circles exist.
func CircleCount() int { return len(circles) }

// EscrowHeld returns ugnot currently held by the realm for open pots.
func EscrowHeld() int64 { return held }

// CircleInfo returns a one-line summary of one circle.
func CircleInfo(id int64) string {
	c := findCircle(id)
	return "#" + strconv.FormatInt(c.ID, 10) + " " + c.Name +
		" | " + c.status() +
		" | members " + strconv.Itoa(len(c.Members)) + "/" + strconv.Itoa(c.Seats) +
		" | contribution " + strconv.FormatInt(c.Contribution, 10) + "ugnot" +
		" | pot " + strconv.FormatInt(c.Pot(), 10) + "ugnot" +
		" | round " + strconv.Itoa(c.Round) +
		" | paid " + strconv.Itoa(len(c.Paid)) + "/" + strconv.Itoa(len(c.Members))
}

// Reputation returns a member's public record.
func Reputation(who address) string {
	for _, s := range stats {
		if s.Addr == who {
			return who.String() + " contributions=" + strconv.Itoa(s.Contributions) +
				" pots=" + strconv.Itoa(s.Pots) +
				" circlesDone=" + strconv.Itoa(s.CirclesDone)
		}
	}
	return who.String() + " contributions=0 pots=0 circlesDone=0"
}

func gnot(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	fs := strconv.FormatInt(frac+1_000_000, 10)[1:]
	fs = strings.TrimRight(fs, "0")
	return strconv.FormatInt(whole, 10) + "." + fs + " GNOT"
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) > 14 {
		return s[:8] + "…" + s[len(s)-4:]
	}
	return s
}

// Render is the gnoweb UI: "" lists circles, "circle/<id>" shows one
// circle's rotation table, "reputation" shows the member leaderboard.
func Render(path string) string {
	if strings.HasPrefix(path, "circle/") {
		id, err := strconv.ParseInt(strings.TrimPrefix(path, "circle/"), 10, 64)
		if err != nil {
			return "# Arisan Circle\n\nUnknown circle."
		}
		for _, c := range circles {
			if c.ID == id {
				return renderCircle(c)
			}
		}
		return "# Arisan Circle\n\nCircle not found."
	}
	if path == "reputation" {
		return renderReputation()
	}
	var b strings.Builder
	b.WriteString("# ⭕ Arisan Circle\n\n")
	b.WriteString("Trustless rotating savings circles (arisan / ROSCA) on Gno.land. ")
	b.WriteString("Everyone contributes the same each round; each round one member takes the whole pot; ")
	b.WriteString("the realm — not a person — holds the money.\n\n")
	b.WriteString("**Circles:** " + strconv.Itoa(len(circles)) +
		" · **Escrow held:** " + gnot(held) +
		" · [Reputation leaderboard](reputation)\n\n")
	if len(circles) == 0 {
		b.WriteString("_No circles yet. Create the first one with `CreateCircle`._\n")
	}
	for _, c := range circles {
		b.WriteString("## [#" + strconv.FormatInt(c.ID, 10) + " " + c.Name + "](circle/" +
			strconv.FormatInt(c.ID, 10) + ")\n\n")
		b.WriteString("- Status: **" + c.status() + "**\n")
		b.WriteString("- Members: " + strconv.Itoa(len(c.Members)) + "/" + strconv.Itoa(c.Seats) + "\n")
		b.WriteString("- Contribution: " + gnot(c.Contribution) + " per round · Pot: " + gnot(c.Pot()) + "\n")
		if c.Started && !c.Finished {
			b.WriteString("- Round " + strconv.Itoa(c.Round) + " of " + strconv.Itoa(len(c.Members)) +
				" · paid " + strconv.Itoa(len(c.Paid)) + "/" + strconv.Itoa(len(c.Members)) +
				" · pot goes to `" + shortAddr(c.Recipient()) + "`\n")
		}
		b.WriteString("\n")
	}
	b.WriteString("---\n\nCreate: `CreateCircle(name, contributionUgnot, seats)` · Join: `Join(id)` · " +
		"Start: `Start(id)` · Pay: `Contribute(id)` with `-send <contribution>ugnot` · " +
		"Take pot: `ClaimPot(id)`\n")
	return b.String()
}

func renderCircle(c *Circle) string {
	var b strings.Builder
	b.WriteString("# ⭕ #" + strconv.FormatInt(c.ID, 10) + " " + c.Name + "\n\n")
	b.WriteString("- Status: **" + c.status() + "**\n")
	b.WriteString("- Creator: `" + c.Creator.String() + "`\n")
	b.WriteString("- Contribution: " + gnot(c.Contribution) + " per member per round\n")
	b.WriteString("- Pot each round: **" + gnot(c.Pot()) + "**\n")
	if c.Started {
		b.WriteString("- Round: " + strconv.Itoa(c.Round) + " of " + strconv.Itoa(len(c.Members)) + "\n")
	}
	b.WriteString("\n| Turn | Member | This round |\n|---|---|---|\n")
	for i, m := range c.Members {
		mark := ""
		if c.Started && !c.Finished {
			if i+1 < c.Round {
				mark = "pot received ✅"
			} else if i+1 == c.Round {
				if hasPaid(c, m) {
					mark = "paid ✅ · **pot this round**"
				} else {
					mark = "not paid yet · **pot this round**"
				}
			} else if hasPaid(c, m) {
				mark = "paid ✅"
			} else {
				mark = "not paid yet"
			}
		}
		if c.Finished {
			mark = "pot received ✅"
		}
		b.WriteString("| " + strconv.Itoa(i+1) + " | `" + shortAddr(m) + "` | " + mark + " |\n")
	}
	b.WriteString("\n[← All circles](.)\n")
	return b.String()
}

func renderReputation() string {
	var b strings.Builder
	b.WriteString("# 🏆 Arisan reputation\n\n")
	b.WriteString("Public record of every contribution and completed circle. ")
	b.WriteString("A member who always pays on time is visible to the next circle that invites them.\n\n")
	if len(stats) == 0 {
		b.WriteString("_No activity yet._\n")
		return b.String()
	}
	// Simple insertion sort by contributions, descending (small N).
	sorted := make([]*Stat, len(stats))
	copy(sorted, stats)
	for i := 1; i < len(sorted); i++ {
		for j := i; j > 0 && sorted[j].Contributions > sorted[j-1].Contributions; j-- {
			sorted[j], sorted[j-1] = sorted[j-1], sorted[j]
		}
	}
	b.WriteString("| Member | Contributions | Pots received | Circles completed |\n|---|---|---|---|\n")
	for _, s := range sorted {
		b.WriteString("| `" + shortAddr(s.Addr) + "` | " + strconv.Itoa(s.Contributions) +
			" | " + strconv.Itoa(s.Pots) + " | " + strconv.Itoa(s.CirclesDone) + " |\n")
	}
	b.WriteString("\n[← All circles](.)\n")
	return b.String()
}
