// Package ronde is Ronde: arisan (rotating savings circle / ROSCA) run
// entirely in a Gno realm, on Gno.land.
//
// Built for the Gnome Tavern Hackathon (DoraHacks / Gno.land).
//
// Unofficial project. Ronde is an independent entry in the Gnome Tavern
// Hackathon. It is not affiliated with, endorsed by, or connected to
// Gno.land, the Gno team, or DoraHacks. The name contains no "Gno"
// prefix, as the hackathon rules require.
//
// # The idea in plain English
//
// Arisan is how millions of Indonesians save together: a circle of
// friends each puts the same amount into a pot every round, and each
// round one member takes the whole pot, until everyone has taken it
// once. It runs on trust and a notebook. The organiser holds the money,
// the draw happens in a living room, and if someone stops paying after
// their turn, everyone else eats the loss with no record of it.
//
// Ronde moves the notebook and the pot on-chain:
//
//  1. An organiser creates a circle: name, fixed contribution per round
//     (ugnot), max members, round length in minutes.
//  2. Members join while the circle is open. The organiser starts it
//     with at least 3 members. Rounds = members, so everyone wins once.
//  3. Every round, each member pays exactly the contribution into the
//     realm. The moment the last member pays, the realm draws the
//     winner from members who have not won yet and pays them the pot.
//  4. If the round deadline passes with payments missing, anyone can
//     close the round: the winner is drawn the same way and receives
//     whatever was actually collected. Members who did not pay get a
//     public strike on their on-chain reputation.
//  5. Reputation is permanent and portable: rounds paid, rounds missed,
//     pots won, total won — readable for any address, across circles.
//
// The draw is deterministic and auditable: sha256 over the circle id,
// round, deadline, paid count and member list, modulo the eligible
// members. It is not a VRF; anyone can recompute it from public state,
// and nobody — including the organiser — can pick the winner by hand.
//
// Money rules: contributions are exact (over/underpayment panics),
// only direct user calls may pay, state is updated before any coin
// moves, and the realm only ever sends a pot it has already collected.
package ronde

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"strconv"
	"strings"
	"time"
)

const (
	denom            = "ugnot"
	minMembers       = 3
	maxMembersCap    = 50
	maxContribution  = 1000000000000 // 1,000,000 GNOT per round, overflow guard
	maxRoundMinutes  = 525600        // 365 days
	maxNameLen       = 60
	maxCirclesListed = 50
)

// Status is a circle's lifecycle state.
type Status int

const (
	StatusOpen Status = iota
	StatusActive
	StatusDone
	StatusCancelled
)

func (s Status) String() string {
	switch s {
	case StatusOpen:
		return "open (joining)"
	case StatusActive:
		return "active"
	case StatusDone:
		return "done"
	case StatusCancelled:
		return "cancelled"
	}
	return "unknown"
}

// RoundResult records one finished round.
type RoundResult struct {
	Round   int
	Winner  address
	Pot     int64 // ugnot actually paid out
	Paid    int   // members who paid this round
	Members int
}

// Circle is one arisan circle.
type Circle struct {
	ID            int
	Name          string
	Organizer     address
	Contribution  int64 // ugnot per member per round
	MaxMembers    int
	RoundMinutes  int64
	Status        Status
	Members       []address
	Round         int // current round, 1-based; 0 before start
	Deadline      int64
	PaidThisRound []address
	Won           []address
	Results       []RoundResult
	CreatedAt     int64
}

// Reputation is an address's permanent record across all circles.
type Reputation struct {
	CirclesJoined int
	RoundsPaid    int
	RoundsMissed  int
	PotsWon       int
	TotalWon      int64 // ugnot
	TotalPaid     int64 // ugnot
}

var (
	circles   []*Circle
	reps      = make(map[address]Reputation)
	totalPots int64 // ugnot paid out, all circles
)

// CreateCircle opens a new circle. The caller is the organiser and
// automatically member #1. Returns the circle id.
func CreateCircle(cur realm, name string, contribution int64, maxMembers int, roundMinutes int64) int {
	caller := callerOf(cur)
	name = sanitize(name)
	if name == "" {
		panic("name must not be empty")
	}
	if contribution <= 0 || contribution > maxContribution {
		panic("contribution out of range")
	}
	if maxMembers < minMembers || maxMembers > maxMembersCap {
		panic("maxMembers out of range (3-50)")
	}
	if roundMinutes < 1 || roundMinutes > maxRoundMinutes {
		panic("roundMinutes out of range (1-525600)")
	}
	c := &Circle{
		ID:           len(circles) + 1,
		Name:         name,
		Organizer:    caller,
		Contribution: contribution,
		MaxMembers:   maxMembers,
		RoundMinutes: roundMinutes,
		Status:       StatusOpen,
		Members:      []address{caller},
		CreatedAt:    time.Now().Unix(),
	}
	circles = append(circles, c)
	bumpRep(caller, func(r *Reputation) { r.CirclesJoined++ })
	return c.ID
}

// Join adds the caller to an open circle.
func Join(cur realm, circleID int) {
	caller := callerOf(cur)
	c := mustCircle(circleID)
	if c.Status != StatusOpen {
		panic("circle is not open for joining")
	}
	if isMember(c, caller) {
		panic("already a member")
	}
	if len(c.Members) >= c.MaxMembers {
		panic("circle is full")
	}
	c.Members = append(c.Members, caller)
	bumpRep(caller, func(r *Reputation) { r.CirclesJoined++ })
}

// Start begins round 1. Organiser only, at least 3 members.
func Start(cur realm, circleID int) {
	caller := callerOf(cur)
	c := mustCircle(circleID)
	if caller != c.Organizer {
		panic("only the organiser can start")
	}
	if c.Status != StatusOpen {
		panic("circle is not open")
	}
	if len(c.Members) < minMembers {
		panic("need at least 3 members to start")
	}
	c.Status = StatusActive
	c.Round = 1
	c.Deadline = time.Now().Unix() + c.RoundMinutes*60
}

// Cancel closes an open circle before it starts. No money has moved
// yet at that point, so there is nothing to refund. Organiser only.
func Cancel(cur realm, circleID int) {
	caller := callerOf(cur)
	c := mustCircle(circleID)
	if caller != c.Organizer {
		panic("only the organiser can cancel")
	}
	if c.Status != StatusOpen {
		panic("only an open circle can be cancelled")
	}
	c.Status = StatusCancelled
}

// Pay pays the caller's exact contribution for the current round.
// Attach exactly Contribution ugnot to the call. When the last member
// pays, the draw runs and the pot is paid out in the same transaction.
func Pay(cur realm, circleID int) {
	if !cur.Previous().IsUserCall() {
		panic("only direct user calls can pay")
	}
	caller := cur.Previous().Address()
	c := mustCircle(circleID)
	if c.Status != StatusActive {
		panic("circle is not active")
	}
	if !isMember(c, caller) {
		panic("not a member of this circle")
	}
	if hasPaid(c, caller) {
		panic("already paid this round")
	}
	sent := unsafe.OriginSend()
	for _, coin := range sent {
		if coin.Denom != denom {
			panic("only ugnot accepted")
		}
	}
	if sent.AmountOf(denom) != c.Contribution {
		panic("must pay exactly the contribution")
	}
	c.PaidThisRound = append(c.PaidThisRound, caller)
	bumpRep(caller, func(r *Reputation) {
		r.RoundsPaid++
		r.TotalPaid += c.Contribution
	})
	if len(c.PaidThisRound) == len(c.Members) {
		finishRound(cur, c)
	}
}

// CloseRound ends a round whose deadline has passed with payments
// missing. Anyone may call it. The winner receives what was collected;
// members who did not pay get a strike.
func CloseRound(cur realm, circleID int) {
	callerOf(cur)
	c := mustCircle(circleID)
	if c.Status != StatusActive {
		panic("circle is not active")
	}
	if time.Now().Unix() < c.Deadline {
		panic("round deadline has not passed")
	}
	finishRound(cur, c)
}

// finishRound draws the winner, records strikes, pays the pot, and
// advances or completes the circle. State first, coins last.
func finishRound(cur realm, c *Circle) {
	eligible := make([]address, 0, len(c.Members))
	for _, m := range c.Members {
		if !contains(c.Won, m) {
			eligible = append(eligible, m)
		}
	}
	if len(eligible) == 0 {
		panic("no eligible winner") // unreachable: rounds == members
	}
	winner := eligible[drawIndex(c, len(eligible))]
	pot := c.Contribution * int64(len(c.PaidThisRound))
	paidCount := len(c.PaidThisRound)

	for _, m := range c.Members {
		if !hasPaid(c, m) {
			bumpRep(m, func(r *Reputation) { r.RoundsMissed++ })
		}
	}
	c.Won = append(c.Won, winner)
	c.Results = append(c.Results, RoundResult{
		Round: c.Round, Winner: winner, Pot: pot,
		Paid: paidCount, Members: len(c.Members),
	})
	bumpRep(winner, func(r *Reputation) {
		r.PotsWon++
		r.TotalWon += pot
	})
	totalPots += pot
	c.PaidThisRound = nil
	if c.Round >= len(c.Members) {
		c.Status = StatusDone
		c.Deadline = 0
	} else {
		c.Round++
		c.Deadline = time.Now().Unix() + c.RoundMinutes*60
	}
	if pot > 0 {
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(cur.Address(), winner, chain.Coins{chain.NewCoin(denom, pot)})
	}
}

// drawIndex is the auditable draw: sha256 over public state only.
func drawIndex(c *Circle, n int) int {
	var sb strings.Builder
	sb.WriteString(strconv.Itoa(c.ID))
	sb.WriteString("|")
	sb.WriteString(strconv.Itoa(c.Round))
	sb.WriteString("|")
	sb.WriteString(strconv.FormatInt(c.Deadline, 10))
	sb.WriteString("|")
	sb.WriteString(strconv.Itoa(len(c.PaidThisRound)))
	for _, m := range c.Members {
		sb.WriteString("|")
		sb.WriteString(string(m))
	}
	sum := sha256.Sum256([]byte(sb.String()))
	v := uint64(sum[0])<<56 | uint64(sum[1])<<48 | uint64(sum[2])<<40 |
		uint64(sum[3])<<32 | uint64(sum[4])<<24 | uint64(sum[5])<<16 |
		uint64(sum[6])<<8 | uint64(sum[7])
	return int(v % uint64(n))
}

// --- views (read-only, no realm needed) ---

// CircleCount returns how many circles exist.
func CircleCount() int { return len(circles) }

// TotalPotsPaid returns total ugnot paid out across all circles.
func TotalPotsPaid() int64 { return totalPots }

// GetReputation returns a copy of an address's reputation.
func GetReputation(who address) Reputation { return reps[who] }

// Render is the gnoweb page. Paths: "" home, "circle/<id>",
// "member/<address>", "help".
func Render(path string) string {
	if path == "help" {
		return renderHelp()
	}
	if strings.HasPrefix(path, "circle/") {
		id, err := strconv.Atoi(strings.TrimPrefix(path, "circle/"))
		if err != nil || id < 1 || id > len(circles) {
			return "# Ronde\n\nNo such circle.\n"
		}
		return renderCircle(circles[id-1])
	}
	if strings.HasPrefix(path, "member/") {
		return renderMember(address(strings.TrimPrefix(path, "member/")))
	}
	return renderHome()
}

func renderHome() string {
	var sb strings.Builder
	sb.WriteString("# Ronde — arisan, on-chain\n\n")
	sb.WriteString("Rotating savings circles (arisan / ROSCA) with the pot, the draw, ")
	sb.WriteString("and everyone's payment record on-chain. No organiser holding the money, ")
	sb.WriteString("no notebook, no living-room draw.\n\n")
	sb.WriteString("- Circles: **" + strconv.Itoa(len(circles)) + "**\n")
	sb.WriteString("- Pots paid out: **" + gnot(totalPots) + "**\n\n")
	sb.WriteString("## How to play\n\n")
	sb.WriteString("1. `CreateCircle(name, contributionUgnot, maxMembers, roundMinutes)` — you are member #1.\n")
	sb.WriteString("2. Friends `Join(circleID)` while it is open.\n")
	sb.WriteString("3. Organiser `Start(circleID)` (min 3 members). Rounds = members; everyone wins once.\n")
	sb.WriteString("4. Every round each member `Pay(circleID)` with exactly the contribution attached. ")
	sb.WriteString("Last payment triggers the draw and pays the pot instantly.\n")
	sb.WriteString("5. Deadline passed with payments missing? Anyone calls `CloseRound(circleID)`: ")
	sb.WriteString("winner gets what was collected, non-payers get a public strike.\n\n")
	sb.WriteString("See `:help` for the full rules, `:circle/<id>` for a circle, ")
	sb.WriteString("`:member/<address>` for a reputation.\n\n")
	sb.WriteString("## Circles\n\n")
	if len(circles) == 0 {
		sb.WriteString("_No circles yet. Create the first one from the Actions tab._\n")
		return sb.String()
	}
	start := 0
	if len(circles) > maxCirclesListed {
		start = len(circles) - maxCirclesListed
		sb.WriteString("_(showing latest " + strconv.Itoa(maxCirclesListed) + ")_\n\n")
	}
	sb.WriteString("| # | Name | Status | Members | Contribution | Round |\n")
	sb.WriteString("|---|------|--------|---------|--------------|-------|\n")
	for i := len(circles) - 1; i >= start; i-- {
		c := circles[i]
		sb.WriteString("| " + strconv.Itoa(c.ID) + " | " + c.Name + " | " + c.Status.String() +
			" | " + strconv.Itoa(len(c.Members)) + "/" + strconv.Itoa(c.MaxMembers) +
			" | " + gnot(c.Contribution) + " | " + roundLabel(c) + " |\n")
	}
	return sb.String()
}

func renderCircle(c *Circle) string {
	var sb strings.Builder
	sb.WriteString("# Circle #" + strconv.Itoa(c.ID) + " — " + c.Name + "\n\n")
	sb.WriteString("- Status: **" + c.Status.String() + "**\n")
	sb.WriteString("- Organiser: `" + string(c.Organizer) + "`\n")
	sb.WriteString("- Contribution: **" + gnot(c.Contribution) + "** per member per round\n")
	sb.WriteString("- Pot when everyone pays: **" + gnot(c.Contribution*int64(len(c.Members))) + "**\n")
	sb.WriteString("- Members: " + strconv.Itoa(len(c.Members)) + "/" + strconv.Itoa(c.MaxMembers) + "\n")
	sb.WriteString("- Round length: " + strconv.FormatInt(c.RoundMinutes, 10) + " minutes\n")
	if c.Status == StatusActive {
		sb.WriteString("- Current round: **" + strconv.Itoa(c.Round) + " of " + strconv.Itoa(len(c.Members)) + "**\n")
		sb.WriteString("- Deadline (unix): " + strconv.FormatInt(c.Deadline, 10) + "\n")
		sb.WriteString("- Paid this round: " + strconv.Itoa(len(c.PaidThisRound)) + "/" + strconv.Itoa(len(c.Members)) + "\n")
	}
	sb.WriteString("\n## Members\n\n")
	sb.WriteString("| Member | Paid this round | Won a pot | Strikes (all circles) |\n")
	sb.WriteString("|--------|-----------------|-----------|-----------------------|\n")
	for _, m := range c.Members {
		paid := "—"
		if c.Status == StatusActive {
			if hasPaid(c, m) {
				paid = "yes"
			} else {
				paid = "no"
			}
		}
		won := "no"
		if contains(c.Won, m) {
			won = "yes"
		}
		sb.WriteString("| `" + string(m) + "` | " + paid + " | " + won + " | " +
			strconv.Itoa(reps[m].RoundsMissed) + " |\n")
	}
	if len(c.Results) > 0 {
		sb.WriteString("\n## Results\n\n")
		sb.WriteString("| Round | Winner | Pot | Paid |\n|-------|--------|-----|------|\n")
		for _, r := range c.Results {
			sb.WriteString("| " + strconv.Itoa(r.Round) + " | `" + string(r.Winner) + "` | " +
				gnot(r.Pot) + " | " + strconv.Itoa(r.Paid) + "/" + strconv.Itoa(r.Members) + " |\n")
		}
	}
	return sb.String()
}

func renderMember(who address) string {
	r := reps[who]
	var sb strings.Builder
	sb.WriteString("# Reputation — `" + string(who) + "`\n\n")
	sb.WriteString("- Circles joined: **" + strconv.Itoa(r.CirclesJoined) + "**\n")
	sb.WriteString("- Rounds paid: **" + strconv.Itoa(r.RoundsPaid) + "**\n")
	sb.WriteString("- Rounds missed (strikes): **" + strconv.Itoa(r.RoundsMissed) + "**\n")
	sb.WriteString("- Pots won: **" + strconv.Itoa(r.PotsWon) + "**\n")
	sb.WriteString("- Total paid in: **" + gnot(r.TotalPaid) + "**\n")
	sb.WriteString("- Total won: **" + gnot(r.TotalWon) + "**\n")
	if r.RoundsPaid+r.RoundsMissed > 0 {
		pct := r.RoundsPaid * 100 / (r.RoundsPaid + r.RoundsMissed)
		sb.WriteString("- Reliability: **" + strconv.Itoa(pct) + "%** of rounds paid\n")
	}
	sb.WriteString("\nThis record is permanent, public, and follows the address across every circle.\n")
	return sb.String()
}

func renderHelp() string {
	return "# Ronde — rules\n\n" +
		"**Arisan** (ROSCA): a circle saves together. Each round everyone pays the same " +
		"contribution; one member who has not won yet takes the whole pot. Rounds equal " +
		"members, so everyone takes the pot exactly once.\n\n" +
		"## Functions\n\n" +
		"- `CreateCircle(name, contribution, maxMembers, roundMinutes)` → circle id. " +
		"Contribution in ugnot (1 GNOT = 1,000,000 ugnot). Members 3–50, round 1 minute–365 days.\n" +
		"- `Join(circleID)` — while open, once per address.\n" +
		"- `Start(circleID)` — organiser only, min 3 members.\n" +
		"- `Pay(circleID)` — attach exactly the contribution. Last payer triggers draw + payout.\n" +
		"- `CloseRound(circleID)` — anyone, after the deadline. Winner gets what was " +
		"collected; non-payers get a strike.\n" +
		"- `Cancel(circleID)` — organiser only, before start (no money has moved).\n\n" +
		"## The draw\n\n" +
		"Deterministic and auditable: `sha256(circleID|round|deadline|paidCount|members)` " +
		"modulo eligible members. Anyone can recompute it from public state. It is not a " +
		"VRF — the organiser cannot choose the winner, but a sophisticated actor who " +
		"controls payment timing has limited influence over the seed inputs. For friendly " +
		"circles this beats a living-room draw; for adversarial pots, use a VRF.\n\n" +
		"## Honest limitations\n\n" +
		"- A member who wins early and stops paying cannot be forced to pay; they get " +
		"strikes and later pots shrink. That is the real arisan risk, made visible.\n" +
		"- Testnet GNOT has no value. Do not use this realm for real money as-is.\n"
}

// --- helpers ---

func callerOf(cur realm) address {
	if !cur.Previous().IsUserCall() {
		panic("only direct user calls accepted")
	}
	return cur.Previous().Address()
}

func mustCircle(id int) *Circle {
	if id < 1 || id > len(circles) {
		panic("no such circle")
	}
	return circles[id-1]
}

func isMember(c *Circle, who address) bool { return contains(c.Members, who) }
func hasPaid(c *Circle, who address) bool  { return contains(c.PaidThisRound, who) }

func contains(list []address, who address) bool {
	for _, a := range list {
		if a == who {
			return true
		}
	}
	return false
}

func bumpRep(who address, f func(*Reputation)) {
	r := reps[who]
	f(&r)
	reps[who] = r
}

func sanitize(name string) string {
	name = strings.TrimSpace(name)
	var sb strings.Builder
	for _, ch := range name {
		if ch == '|' || ch == '`' || ch == '<' || ch == '>' || ch == '\n' || ch == '\r' {
			sb.WriteRune(' ')
		} else {
			sb.WriteRune(ch)
		}
	}
	out := strings.TrimSpace(sb.String())
	if len(out) > maxNameLen {
		out = out[:maxNameLen]
	}
	return out
}

func gnot(ugnot int64) string {
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	fs := strconv.FormatInt(frac+1000000, 10)[1:]
	fs = strings.TrimRight(fs, "0")
	return strconv.FormatInt(whole, 10) + "." + fs + " GNOT"
}

func roundLabel(c *Circle) string {
	if c.Status == StatusActive {
		return strconv.Itoa(c.Round) + "/" + strconv.Itoa(len(c.Members))
	}
	return "—"
}
