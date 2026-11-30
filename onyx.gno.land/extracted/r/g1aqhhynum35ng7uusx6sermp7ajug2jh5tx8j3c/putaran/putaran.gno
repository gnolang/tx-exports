// Putaran — on-chain rotating savings circles (arisan / ROSCA) for Gno.land.
//
// An arisan is a rotating savings and credit association used all over
// Indonesia: every member contributes a fixed amount each round, and the
// whole pot goes to one member per round until everyone has received it
// exactly once. Putaran moves that mechanic into a realm: contributions are
// real coins sent with the call, the pot is paid out automatically by the
// realm the moment a round is complete, and the full history (members,
// contributions, recipients) stays publicly readable on-chain. No treasurer
// holds the cash, and no one can quietly skip a round.
package putaran

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

const (
	denom           = "ugnot"
	minMembers      = 3
	maxMembersLimit = 12
	maxNameLen      = 64

	statusOpen      = "open"
	statusActive    = "active"
	statusCompleted = "completed"
)

// Payout records one completed round: who received the pot and how much.
type Payout struct {
	Round     int
	Recipient address
	Amount    int64
}

// Circle is one rotating savings circle.
type Circle struct {
	ID           uint64
	Name         string
	Creator      address
	Contribution int64 // ugnot each member sends per round
	MaxMembers   int
	Members      []address // join order == payout rotation order
	Status       string    // open -> active -> completed
	Round        int       // current round, 1-based; 0 while open
	Contributed  []address // members who already contributed in the current round
	Payouts      []Payout   // one entry per completed round
}

var (
	circles []*Circle
	nextID  uint64 = 1
)

// CreateCircle opens a new circle. The creator automatically becomes the
// first member; the circle turns active once it fills up.
func CreateCircle(cur realm, name string, contribution int64, maxMembers int64) uint64 {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	name = strings.TrimSpace(name)
	if name == "" {
		panic("circle name must not be empty")
	}
	if len(name) > maxNameLen {
		panic("circle name too long")
	}
	if contribution <= 0 {
		panic("contribution must be positive")
	}
	if maxMembers < minMembers || maxMembers > maxMembersLimit {
		panic("max members out of range")
	}
	caller := cur.Previous().Address()
	c := &Circle{
		ID:           nextID,
		Name:         name,
		Creator:      caller,
		Contribution: contribution,
		MaxMembers:   int(maxMembers),
		Members:      []address{caller},
		Status:       statusOpen,
	}
	circles = append(circles, c)
	nextID++
	return c.ID
}

// JoinCircle adds the caller to an open circle. When the last seat is taken
// the circle becomes active and round 1 begins.
func JoinCircle(cur realm, id uint64) {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	c := findCircle(id)
	if c == nil {
		panic("circle not found")
	}
	if c.Status != statusOpen {
		panic("circle is not open")
	}
	caller := cur.Previous().Address()
	if isMember(c, caller) {
		panic("already a member")
	}
	c.Members = append(c.Members, caller)
	if len(c.Members) == c.MaxMembers {
		c.Status = statusActive
		c.Round = 1
	}
}

// Contribute records the caller's contribution for the current round. The
// exact contribution amount must be sent with the call (in ugnot); the coins
// land in the realm account. When every member has contributed, the realm
// immediately pays the whole pot to the member whose turn it is, records the
// payout, and advances the round. After every member has received the pot
// exactly once, the circle is completed.
func Contribute(cur realm, id uint64) {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	c := findCircle(id)
	if c == nil {
		panic("circle not found")
	}
	if c.Status != statusActive {
		panic("circle is not active")
	}
	caller := cur.Previous().Address()
	if !isMember(c, caller) {
		panic("not a member")
	}
	if hasContributed(c, caller) {
		panic("already contributed this round")
	}
	var sentAmt int64
	for _, coin := range unsafe.OriginSend() {
		if coin.Denom == denom {
			sentAmt += coin.Amount
		}
	}
	if sentAmt != c.Contribution {
		panic("must send exactly the contribution amount")
	}

	c.Contributed = append(c.Contributed, caller)
	if len(c.Contributed) < len(c.Members) {
		return
	}

	// Round complete: pay the pot to this round's recipient.
	recipient := c.Members[(c.Round-1)%len(c.Members)]
	pot := c.Contribution * int64(len(c.Members))
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), recipient, chain.NewCoins(chain.NewCoin(denom, pot)))
	c.Payouts = append(c.Payouts, Payout{Round: c.Round, Recipient: recipient, Amount: pot})
	c.Contributed = nil
	if c.Round >= len(c.Members) {
		c.Status = statusCompleted
	} else {
		c.Round++
	}
}

// CircleCount returns how many circles exist.
func CircleCount() int {
	return len(circles)
}

// Render shows the circle list (empty path) or one circle's detail (path =
// circle id): members, who already contributed this round, and the payout
// history.
func Render(path string) string {
	if path == "" {
		var sb strings.Builder
		sb.WriteString("# Putaran — Rotating Savings Circles (Arisan On-Chain)\n\n")
		if len(circles) == 0 {
			sb.WriteString("No circles yet. Create the first one with CreateCircle.\n")
			return sb.String()
		}
		for _, c := range circles {
			sb.WriteString("- [" + sanitize(c.Name) + "](:" + strconv.FormatUint(c.ID, 10) + ")")
			sb.WriteString(" — " + c.Status)
			sb.WriteString(", " + strconv.Itoa(len(c.Members)) + "/" + strconv.Itoa(c.MaxMembers) + " members")
			sb.WriteString(", contribution " + strconv.FormatInt(c.Contribution, 10) + "ugnot\n")
		}
		return sb.String()
	}
	id, err := strconv.ParseUint(path, 10, 64)
	if err != nil {
		return "invalid circle id"
	}
	c := findCircle(id)
	if c == nil {
		return "circle not found"
	}
	var sb strings.Builder
	sb.WriteString("# Circle: " + sanitize(c.Name) + "\n\n")
	sb.WriteString("- Status: " + c.Status + "\n")
	sb.WriteString("- Creator: " + c.Creator.String() + "\n")
	sb.WriteString("- Contribution: " + strconv.FormatInt(c.Contribution, 10) + "ugnot per member per round\n")
	if c.Status != statusOpen {
		sb.WriteString("- Current round: " + strconv.Itoa(c.Round) + " of " + strconv.Itoa(len(c.Members)) + "\n")
	}
	sb.WriteString("\n## Members (payout order)\n\n")
	for i, m := range c.Members {
		mark := ""
		if c.Status == statusActive && hasContributed(c, m) {
			mark = " — contributed this round"
		}
		sb.WriteString(strconv.Itoa(i+1) + ". " + m.String() + mark + "\n")
	}
	if len(c.Payouts) > 0 {
		sb.WriteString("\n## Payout history\n\n")
		for _, p := range c.Payouts {
			sb.WriteString("- Round " + strconv.Itoa(p.Round) + ": " + p.Recipient.String() +
				" received " + strconv.FormatInt(p.Amount, 10) + "ugnot\n")
		}
	}
	return sb.String()
}

func findCircle(id uint64) *Circle {
	for _, c := range circles {
		if c.ID == id {
			return c
		}
	}
	return nil
}

func isMember(c *Circle, a address) bool {
	for _, m := range c.Members {
		if m == a {
			return true
		}
	}
	return false
}

func hasContributed(c *Circle, a address) bool {
	for _, m := range c.Contributed {
		if m == a {
			return true
		}
	}
	return false
}

// sanitize strips markdown control characters from user-supplied text before
// it is printed by Render, so a circle name cannot inject markup into the
// public page. (Kept local and minimal for now; the full
// gno.land/p/nt/markdown/sanitize package can replace it later.)
func sanitize(s string) string {
	r := strings.NewReplacer(
		"#", " ", "*", " ", "_", " ", "[", " ", "]", " ",
		"<", " ", ">", " ", "`", " ", "\n", " ", "\r", " ",
	)
	return r.Replace(s)
}
