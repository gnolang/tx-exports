package tavernpot

import (
	"strconv"
	"strings"

	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
)

// TavernPot is an on-chain bidding arisan (rotating savings circle) for
// Gno.land, modelled on the Indonesian "arisan lelang" variant.
//
// A circle has a fixed contribution (in ugnot) and an ordered member list.
// Every round, each member pays the contribution once. Members who want the
// pot early place a bid: the discount they are willing to give up. When the
// last member pays, the highest bidder who has not yet won this cycle
// receives the pot minus their discount, and the discount is split equally
// among the other members. With no bids, the pot rotates in member order.
// Nobody holds the pot: the realm holds it, and every rule is public code.
type Circle struct {
	Name         string
	Contribution int64
	Members      []address
	Paid         []bool
	Bids         []int64
	Won          []bool
	Round        int
	NextPayout   int
	Pot          int64
	TotalPaidOut int64
}

var circles []*Circle

func validName(name string) bool {
	if len(name) < 3 || len(name) > 40 {
		return false
	}
	for _, r := range name {
		ok := (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') ||
			(r >= '0' && r <= '9') || r == ' ' || r == '-' || r == '_'
		if !ok {
			return false
		}
	}
	return true
}

func getCircle(id int) *Circle {
	if id < 0 || id >= len(circles) {
		panic("circle not found")
	}
	return circles[id]
}

func memberIndex(c *Circle, who address) int {
	for i, m := range c.Members {
		if m == who {
			return i
		}
	}
	return -1
}

// CreateCircle opens a new arisan circle. The caller is the first member.
// Returns the circle ID.
func CreateCircle(cur realm, name string, contribution int64) int {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	if !validName(name) {
		panic("invalid circle name")
	}
	if contribution <= 0 {
		panic("contribution must be positive")
	}
	c := &Circle{
		Name:         name,
		Contribution: contribution,
		Members:      []address{cur.Previous().Address()},
		Paid:         []bool{false},
		Bids:         []int64{0},
		Won:          []bool{false},
		Round:        1,
		NextPayout:   0,
	}
	circles = append(circles, c)
	return len(circles) - 1
}

// JoinCircle adds the caller to a circle. Joining closes as soon as the
// first payment lands, so the member list can never change mid-round.
func JoinCircle(cur realm, id int) {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	c := getCircle(id)
	caller := cur.Previous().Address()
	if memberIndex(c, caller) >= 0 {
		panic("already a member")
	}
	if c.Round != 1 || c.Pot != 0 {
		panic("circle already started")
	}
	for _, p := range c.Paid {
		if p {
			panic("circle already started")
		}
	}
	c.Members = append(c.Members, caller)
	c.Paid = append(c.Paid, false)
	c.Bids = append(c.Bids, 0)
	c.Won = append(c.Won, false)
}

// Bid places (or updates) the caller's discount bid for this round's pot.
// The highest bid from a member who has not yet won this cycle takes the
// pot early; the discount is shared with the other members. Bidding closes
// when the last member pays and the pot is distributed.
func Bid(cur realm, id int, discount int64) {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	c := getCircle(id)
	caller := cur.Previous().Address()
	idx := memberIndex(c, caller)
	if idx < 0 {
		panic("not a member of this circle")
	}
	if c.Won[idx] {
		panic("already won this cycle")
	}
	maxPot := c.Contribution * int64(len(c.Members))
	if discount <= 0 || discount >= maxPot {
		panic("bid must be between 1 and the full pot")
	}
	c.Bids[idx] = discount
}

func pickWinner(c *Circle) (int, int64) {
	best := -1
	var bestBid int64
	for i := range c.Members {
		if c.Won[i] {
			continue
		}
		if c.Bids[i] > bestBid {
			best = i
			bestBid = c.Bids[i]
		}
	}
	if best >= 0 {
		return best, bestBid
	}
	// No bids: rotate in member order, skipping members who already won.
	for k := 0; k < len(c.Members); k++ {
		i := (c.NextPayout + k) % len(c.Members)
		if !c.Won[i] {
			return i, 0
		}
	}
	return c.NextPayout, 0
}

// Pay pays the caller's contribution for the current round. The caller must
// attach exactly the circle contribution in ugnot. When every member has
// paid, the pot is distributed: the winning bidder (or next in rotation)
// receives the pot minus their discount, and the discount is split equally
// among the other members. Any indivisible remainder stays in the pot.
func Pay(cur realm, id int) string {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	c := getCircle(id)
	caller := cur.Previous().Address()
	idx := memberIndex(c, caller)
	if idx < 0 {
		panic("not a member of this circle")
	}
	if c.Paid[idx] {
		panic("already paid this round")
	}
	sent := unsafe.OriginSend().AmountOf("ugnot")
	if sent != c.Contribution {
		panic("payment must equal the circle contribution")
	}

	c.Paid[idx] = true
	c.Pot += c.Contribution

	for _, p := range c.Paid {
		if !p {
			return "paid: waiting for other members"
		}
	}

	// Everyone paid: distribute the pot.
	winner, discount := pickWinner(c)
	recipient := c.Members[winner]
	payout := c.Pot - discount
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(cur.Address(), recipient, chain.Coins{chain.NewCoin("ugnot", payout)})

	paidOut := payout
	if discount > 0 && len(c.Members) > 1 {
		share := discount / int64(len(c.Members)-1)
		if share > 0 {
			for i, m := range c.Members {
				if i == winner {
					continue
				}
				banker_.SendCoins(cur.Address(), m, chain.Coins{chain.NewCoin("ugnot", share)})
				paidOut += share
			}
		}
	}

	c.Pot -= paidOut
	c.TotalPaidOut += paidOut
	c.Won[winner] = true
	for i := range c.Paid {
		c.Paid[i] = false
		c.Bids[i] = 0
	}
	allWon := true
	for _, w := range c.Won {
		if !w {
			allWon = false
		}
	}
	if allWon {
		for i := range c.Won {
			c.Won[i] = false
		}
	}
	c.Round++
	c.NextPayout = (winner + 1) % len(c.Members)
	return "paid: pot to " + string(recipient)
}

// CircleCount returns how many circles exist.
func CircleCount() int {
	return len(circles)
}

// CircleInfo returns a compact machine-readable summary of one circle.
func CircleInfo(id int) string {
	c := getCircle(id)
	paidCount := 0
	bidCount := 0
	var topBid int64
	for i := range c.Members {
		if c.Paid[i] {
			paidCount++
		}
		if c.Bids[i] > 0 {
			bidCount++
		}
		if c.Bids[i] > topBid {
			topBid = c.Bids[i]
		}
	}
	return "name=" + c.Name +
		" contribution=" + strconv.FormatInt(c.Contribution, 10) +
		" members=" + strconv.Itoa(len(c.Members)) +
		" paid=" + strconv.Itoa(paidCount) +
		" bids=" + strconv.Itoa(bidCount) +
		" topbid=" + strconv.FormatInt(topBid, 10) +
		" round=" + strconv.Itoa(c.Round) +
		" pot=" + strconv.FormatInt(c.Pot, 10) +
		" next=" + string(c.Members[c.NextPayout]) +
		" paidout=" + strconv.FormatInt(c.TotalPaidOut, 10)
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# TavernPot — Bidding Arisan on Gno.land\n\n")
	b.WriteString("Rotating savings circles where members bid a discount to take the pot early, the realm holds the pot, and every rule is public code.\n\n")
	if len(circles) == 0 {
		b.WriteString("No circles yet. Create the first one with `CreateCircle`.\n")
		return b.String()
	}
	for i, c := range circles {
		b.WriteString("- Circle " + strconv.Itoa(i) + ": **" + c.Name + "** — " +
			strconv.Itoa(len(c.Members)) + " members, round " + strconv.Itoa(c.Round) +
			", pot " + strconv.FormatInt(c.Pot, 10) + "ugnot\n")
	}
	return b.String()
}

func renderCircle(id int) string {
	c := getCircle(id)
	var b strings.Builder
	b.WriteString("# " + c.Name + "\n\n")
	b.WriteString("- Contribution: " + strconv.FormatInt(c.Contribution, 10) + "ugnot per round\n")
	b.WriteString("- Round: " + strconv.Itoa(c.Round) + "\n")
	b.WriteString("- Pot held by realm: " + strconv.FormatInt(c.Pot, 10) + "ugnot\n")
	b.WriteString("- Total paid out: " + strconv.FormatInt(c.TotalPaidOut, 10) + "ugnot\n")
	b.WriteString("- Next in rotation: " + string(c.Members[c.NextPayout]) + "\n\n")
	b.WriteString("## Members\n\n")
	for i, m := range c.Members {
		mark := "[ ]"
		if c.Paid[i] {
			mark = "[x]"
		}
		line := "- " + mark + " " + string(m)
		if c.Bids[i] > 0 {
			line += " — bid " + strconv.FormatInt(c.Bids[i], 10) + "ugnot"
		}
		if c.Won[i] {
			line += " — won this cycle"
		}
		b.WriteString(line + "\n")
	}
	return b.String()
}

// Render serves the realm's pages on gnoweb: "" lists circles,
// "circle/<id>" shows one circle's ledger.
func Render(path string) string {
	if path == "" {
		return renderHome()
	}
	if strings.HasPrefix(path, "circle/") {
		id, err := strconv.Atoi(strings.TrimPrefix(path, "circle/"))
		if err != nil {
			return "invalid circle id"
		}
		if id < 0 || id >= len(circles) {
			return "circle not found"
		}
		return renderCircle(id)
	}
	return "unknown page"
}
