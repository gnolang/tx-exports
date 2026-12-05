// Package roundtable implements "Round Table": an on-chain arisan
// (rotating savings circle) realm for the Gnome Tavern Hackathon.
//
// Arisan mechanics:
//   - A circle has N members and a fixed contribution per round.
//   - Each round, every member pays the contribution into the realm.
//   - When all members have paid, the whole pot goes to one member.
//   - The recipient rotates until every member has received the pot once,
//     then the circle completes.
//
// State machine (per circle):
//   Open      -> members can join until the circle is full
//   Active    -> rounds run: collect contributions, then payout
//   Completed -> every member has received the pot exactly once
package roundtable

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

// Circle is one arisan group.
type Circle struct {
	ID            int
	Creator       address
	Contribution  int64 // per-member contribution per round, in ugnot
	MaxMembers    int
	Members       []address
	PaidThisRound map[address]bool
	Received      map[address]bool
	Round         int // current round, 0-based; recipient = Members[Round]
	Pot           int64
	Payouts       []address // recipient of each completed round, in order
	Completed     bool
}

// Global realm state.
var (
	circles []*Circle
	nextID  int
)

func getCircle(circleID int) *Circle {
	if circleID < 0 || circleID >= len(circles) {
		panic("circle not found")
	}
	return circles[circleID]
}

func isMember(c *Circle, who address) bool {
	for _, m := range c.Members {
		if m == who {
			return true
		}
	}
	return false
}

// CreateCircle opens a new arisan circle. The creator is the first member.
func CreateCircle(cur realm, contribution int64, maxMembers int) int {
	if contribution <= 0 {
		panic("contribution must be positive")
	}
	if maxMembers < 2 || maxMembers > 50 {
		panic("member count must be between 2 and 50")
	}
	caller := cur.Previous().Address()
	c := &Circle{
		ID:            nextID,
		Creator:       caller,
		Contribution:  contribution,
		MaxMembers:    maxMembers,
		Members:       []address{caller},
		PaidThisRound: make(map[address]bool),
		Received:      make(map[address]bool),
	}
	circles = append(circles, c)
	nextID++
	return c.ID
}

// JoinCircle adds the caller to an open circle.
func JoinCircle(cur realm, circleID int) {
	c := getCircle(circleID)
	caller := cur.Previous().Address()
	if c.Completed {
		panic("circle already completed")
	}
	if len(c.Members) >= c.MaxMembers {
		panic("circle is full")
	}
	if isMember(c, caller) {
		panic("already a member")
	}
	c.Members = append(c.Members, caller)
}

// Contribute pays the caller's round contribution into the pot.
// The sent coins must match Circle.Contribution exactly.
func Contribute(cur realm, circleID int) {
	c := getCircle(circleID)
	caller := cur.Previous().Address()
	if c.Completed {
		panic("circle already completed")
	}
	if len(c.Members) < c.MaxMembers {
		panic("circle is not full yet")
	}
	if !isMember(c, caller) {
		panic("only members can contribute")
	}
	if c.PaidThisRound[caller] {
		panic("already paid this round")
	}
	sent := unsafe.OriginSend()
	if sent.AmountOf("ugnot") != c.Contribution || len(sent) != 1 {
		panic("sent amount must equal the circle contribution in ugnot")
	}
	c.PaidThisRound[caller] = true
	c.Pot += c.Contribution
}

// PayoutRound sends the pot to this round's recipient once everyone paid,
// then advances the round (or completes the circle after the last round).
func PayoutRound(cur realm, circleID int) {
	c := getCircle(circleID)
	if c.Completed {
		panic("circle already completed")
	}
	if len(c.Members) < c.MaxMembers {
		panic("circle is not full yet")
	}
	for _, m := range c.Members {
		if !c.PaidThisRound[m] {
			panic("not all members have paid this round")
		}
	}
	recipient := c.Members[c.Round]
	if c.Received[recipient] {
		panic("recipient already received the pot")
	}
	pot := c.Pot
	if pot != c.Contribution*int64(len(c.Members)) {
		panic("pot does not match contribution times members")
	}
	// Update state before sending coins out.
	c.Received[recipient] = true
	c.Payouts = append(c.Payouts, recipient)
	c.PaidThisRound = make(map[address]bool)
	c.Pot = 0
	c.Round++
	if c.Round >= len(c.Members) {
		c.Completed = true
	}
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(cur.Address(), recipient, chain.NewCoins(chain.NewCoin("ugnot", pot)))
}

// Render shows every circle: members, who paid this round, next recipient,
// and payout history.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Round Table — on-chain arisan\n\n")
	if len(circles) == 0 {
		b.WriteString("No circles yet. Create the first one from the Actions tab.\n")
		return b.String()
	}
	for _, c := range circles {
		b.WriteString("## Circle #" + strconv.Itoa(c.ID) + "\n\n")
		b.WriteString("- Contribution per round: " + strconv.FormatInt(c.Contribution, 10) + " ugnot\n")
		b.WriteString("- Members: " + strconv.Itoa(len(c.Members)) + "/" + strconv.Itoa(c.MaxMembers) + "\n")
		if c.Completed {
			b.WriteString("- Status: **Completed** — every member received the pot once.\n")
		} else if len(c.Members) < c.MaxMembers {
			b.WriteString("- Status: **Open** — waiting for members to join.\n")
		} else {
			b.WriteString("- Status: **Active**, round " + strconv.Itoa(c.Round+1) + " of " + strconv.Itoa(len(c.Members)) + "\n")
			b.WriteString("- Pot this round: " + strconv.FormatInt(c.Pot, 10) + " ugnot\n")
			b.WriteString("- Next recipient: `" + string(c.Members[c.Round]) + "`\n")
		}
		b.WriteString("\n| Member | Paid this round | Received pot |\n|---|---|---|\n")
		for _, m := range c.Members {
			paid := "no"
			if c.PaidThisRound[m] {
				paid = "yes"
			}
			recv := "no"
			if c.Received[m] {
				recv = "yes"
			}
			b.WriteString("| `" + string(m) + "` | " + paid + " | " + recv + " |\n")
		}
		if len(c.Payouts) > 0 {
			b.WriteString("\nPayout history:\n")
			for i, p := range c.Payouts {
				b.WriteString(strconv.Itoa(i+1) + ". `" + string(p) + "`\n")
			}
		}
		b.WriteString("\n")
	}
	return b.String()
}
