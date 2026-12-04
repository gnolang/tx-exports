// Package roundpot is RoundPot: rotating savings circles (ROSCAs) on
// Gno.land, built for the Gnome Tavern Hackathon.
//
// A savings circle is one of the oldest financial tools in the world —
// a "samity" in Bangladesh, a "chit fund" in India, a "tanda" in
// Mexico, a "susu" in West Africa. A small group of people who trust
// each other each contribute a fixed amount every round; each round,
// one member takes the whole pot, rotating until everyone has had a
// turn. No bank, no interest, no paperwork — just the group's word.
//
// RoundPot keeps the group's word on-chain. This realm holds the
// contributions in escrow and pays each round's pot to the right
// member automatically, in join order, the moment the last
// contribution of the round lands. Nobody — not even the circle's
// creator — can redirect, delay or skim a payout.
//
// Lifecycle: a circle is OPEN while it collects members (no money is
// held). When the last seat fills it turns ACTIVE and round 1 begins.
// Each round, every member contributes exactly the circle's deposit;
// the final contribution triggers the pot payout to that round's
// recipient. After the last round the circle is COMPLETED. A creator
// may cancel a circle only while it is OPEN, before any money moves.
//
// Security notes (following the chain's effective-Gno guidance):
//   - Contribute is payable, so it uses the safe inbound-payment
//     pattern: the IsUserCall() guard on the previous realm, paired
//     with an exact OriginSend() amount check. IsUser() alone is
//     bypassable by ephemeral `maketx run` realms that can consume
//     the coin envelope before calling in.
//   - Payouts follow checks-effects-interactions: round state is
//     fully advanced before the RealmSend banker moves any coin.
//   - Payouts go through a BankerTypeRealmSend banker created from
//     `cur`; the realm never accepts a caller-supplied banker.
package roundpot

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"errors"
	"strconv"
	"strings"

	"gno.land/p/g18t3rteanr4a4h0y209g0xj6muwunjux2prscw2/potlogic"
)

// Circle is one rotating savings circle. Members and Paid are kept as
// slices: circles are small (max 12 members), and slice order is the
// join order that drives the payout rotation.
type Circle struct {
	ID           uint64
	Name         string
	Creator      address
	Deposit      int64 // ugnot each member contributes per round
	MaxMembers   int
	Members      []address
	Status       string // potlogic.Status*
	Round        int      // current round, 1-based while ACTIVE
	Paid         []address // members who already contributed this round
	RoundsDone   int
	TotalPaidOut int64 // ugnot paid out over the circle's life
}

var circles []*Circle

// ------------------------------------------------------------------
// Crossing entry points (called by users with gnokey maketx call)
// ------------------------------------------------------------------

// CreateCircle opens a new savings circle and seats the caller as its
// first member. depositUgnot is the fixed amount every member pays
// each round; maxMembers is the number of seats (2–12). The circle
// starts once every seat is filled.
func CreateCircle(cur realm, name string, depositUgnot int64, maxMembers int) uint64 {
	caller := requireUserCaller(cur)
	id, err := createCircle(caller, name, depositUgnot, maxMembers)
	if err != nil {
		panic(err.Error())
	}
	return id
}

// JoinCircle takes an open seat in a circle. Joining the last seat
// starts the circle: it turns ACTIVE and round 1 begins.
func JoinCircle(cur realm, id uint64) {
	caller := requireUserCaller(cur)
	if err := joinCircle(caller, id); err != nil {
		panic(err.Error())
	}
}

// LeaveCircle gives up a seat in a circle that is still OPEN. The
// creator cannot leave (they cancel instead), and nobody can leave
// once a circle is ACTIVE — by then the rotation is a commitment to
// the whole group.
func LeaveCircle(cur realm, id uint64) {
	caller := requireUserCaller(cur)
	if err := leaveCircle(caller, id); err != nil {
		panic(err.Error())
	}
}

// CancelCircle cancels a circle that is still OPEN. No contributions
// exist yet at that stage, so there is nothing to refund. Only the
// creator can cancel, and only before the circle fills.
func CancelCircle(cur realm, id uint64) {
	caller := requireUserCaller(cur)
	if err := cancelCircle(caller, id); err != nil {
		panic(err.Error())
	}
}

// Contribute pays this round's deposit into the circle. Call it with
// `-send <deposit>ugnot` — the amount must equal the circle's deposit
// exactly. When the last member of the round contributes, the pot
// (deposit × members) is paid to this round's recipient immediately,
// inside the same transaction.
func Contribute(cur realm, id uint64) {
	caller := requireUserCaller(cur)
	paid := originUgnot()
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if _, _, err := contribute(b, unsafe.CurrentRealm().Address(), caller, id, paid); err != nil {
		panic(err.Error())
	}
}

// ------------------------------------------------------------------
// Internal state machine (kept free of crossing/context calls so it
// can be unit tested with a fake banker)
// ------------------------------------------------------------------

func createCircle(creator address, name string, depositUgnot int64, maxMembers int) (uint64, error) {
	if err := potlogic.ValidateCircleParams(name, depositUgnot, maxMembers); err != nil {
		return 0, err
	}
	id := uint64(len(circles)) + 1
	circles = append(circles, &Circle{
		ID:         id,
		Name:       name,
		Creator:    creator,
		Deposit:    depositUgnot,
		MaxMembers: maxMembers,
		Members:    []address{creator},
		Status:     potlogic.StatusOpen,
	})
	return id, nil
}

func joinCircle(actor address, id uint64) error {
	c, err := findCircle(id)
	if err != nil {
		return err
	}
	if c.Status != potlogic.StatusOpen {
		return errors.New("circle is not open for joining")
	}
	if isMember(c, actor) {
		return errors.New("already a member of this circle")
	}
	if len(c.Members) >= c.MaxMembers {
		return errors.New("circle is full")
	}
	c.Members = append(c.Members, actor)
	if len(c.Members) == c.MaxMembers {
		c.Status = potlogic.StatusActive
		c.Round = 1
		c.Paid = nil
	}
	return nil
}

func leaveCircle(actor address, id uint64) error {
	c, err := findCircle(id)
	if err != nil {
		return err
	}
	if c.Status != potlogic.StatusOpen {
		return errors.New("can only leave a circle that is still open")
	}
	if actor == c.Creator {
		return errors.New("the creator cannot leave; cancel the circle instead")
	}
	for i, m := range c.Members {
		if m == actor {
			c.Members = append(c.Members[:i], c.Members[i+1:]...)
			return nil
		}
	}
	return errors.New("not a member of this circle")
}

func cancelCircle(actor address, id uint64) error {
	c, err := findCircle(id)
	if err != nil {
		return err
	}
	if actor != c.Creator {
		return errors.New("only the creator can cancel the circle")
	}
	if c.Status != potlogic.StatusOpen {
		return errors.New("only an open circle can be cancelled")
	}
	c.Status = potlogic.StatusCancelled
	return nil
}

// contribute records one member's payment for the current round. When
// the payment completes the round, it pays the pot to the round's
// recipient and advances the circle. It returns the recipient and the
// amount paid out (zero when the round is still incomplete).
func contribute(b banker.Banker, realmAddr address, actor address, id uint64, paidUgnot int64) (address, int64, error) {
	c, err := findCircle(id)
	if err != nil {
		return "", 0, err
	}
	if c.Status != potlogic.StatusActive {
		return "", 0, errors.New("circle is not active")
	}
	if !isMember(c, actor) {
		return "", 0, errors.New("only members can contribute")
	}
	if err := potlogic.ValidateContribution(paidUgnot, c.Deposit); err != nil {
		return "", 0, err
	}
	if hasPaid(c, actor) {
		return "", 0, errors.New("already contributed this round")
	}

	// Effects first (checks-effects-interactions): record the
	// contribution and, if the round is complete, advance all state
	// before any coin moves.
	c.Paid = append(c.Paid, actor)
	if len(c.Paid) < len(c.Members) {
		return "", 0, nil
	}

	recipient := c.Members[potlogic.RecipientForRound(c.Round, len(c.Members))]
	pot := potlogic.PotSize(c.Deposit, len(c.Members))
	c.RoundsDone++
	c.TotalPaidOut += pot
	c.Paid = nil
	if potlogic.IsFinalRound(c.Round, len(c.Members)) {
		c.Status = potlogic.StatusCompleted
	} else {
		c.Round++
	}

	// Interaction last: release the pot from the realm's escrow.
	b.SendCoins(realmAddr, recipient, chain.Coins{chain.NewCoin("ugnot", pot)})
	return recipient, pot, nil
}

// ------------------------------------------------------------------
// Read-only getters (callable via vm/qeval; GetCircle is the
// machine-readable API for agents and front-ends)
// ------------------------------------------------------------------

// CircleCount returns how many circles have ever been created.
func CircleCount() int {
	return len(circles)
}

// GetCircle returns one circle as a single pipe-delimited,
// machine-readable line:
//
//	RP1|<id>|<status>|<name>|<creator>|<deposit ugnot>|<members>|<max members>|<round>|<paid this round>|<rounds done>|<total paid out ugnot>
func GetCircle(id uint64) string {
	c, err := findCircle(id)
	if err != nil {
		return "RP1|error|" + err.Error()
	}
	return "RP1|" +
		strconv.FormatUint(c.ID, 10) + "|" +
		c.Status + "|" +
		c.Name + "|" +
		string(c.Creator) + "|" +
		strconv.FormatInt(c.Deposit, 10) + "|" +
		strconv.Itoa(len(c.Members)) + "|" +
		strconv.Itoa(c.MaxMembers) + "|" +
		strconv.Itoa(c.Round) + "|" +
		strconv.Itoa(len(c.Paid)) + "|" +
		strconv.Itoa(c.RoundsDone) + "|" +
		strconv.FormatInt(c.TotalPaidOut, 10)
}

// GetMembers returns the circle's member addresses in join order
// (which is also the payout rotation order), comma-separated.
func GetMembers(id uint64) string {
	c, err := findCircle(id)
	if err != nil {
		return ""
	}
	parts := make([]string, len(c.Members))
	for i, m := range c.Members {
		parts[i] = string(m)
	}
	return strings.Join(parts, ",")
}

// LockedUgnot returns the ugnot currently held in escrow across all
// circles: the contributions collected for rounds still in progress.
// It is computed from circle state, so it can never disagree with the
// board.
func LockedUgnot() int64 {
	var total int64
	for _, c := range circles {
		if c.Status == potlogic.StatusActive {
			total += int64(len(c.Paid)) * c.Deposit
		}
	}
	return total
}

// ------------------------------------------------------------------
// Render (gnoweb pages)
// ------------------------------------------------------------------

// Render serves the board at the realm root and a detail page per
// circle at "circle/<id>".
func Render(path string) string {
	if path == "" {
		return renderBoard()
	}
	parts := strings.Split(path, "/")
	if len(parts) == 2 && parts[0] == "circle" {
		id, err := strconv.ParseUint(parts[1], 10, 64)
		if err != nil {
			return "# RoundPot\n\nUnknown circle."
		}
		return renderCircle(id)
	}
	return "# RoundPot\n\nUnknown page — back to [the board](./)."
}

func renderBoard() string {
	var sb strings.Builder
	sb.WriteString("# RoundPot — rotating savings circles\n\n")
	sb.WriteString("One of the world's oldest financial tools, kept on-chain: a small group ")
	sb.WriteString("contributes a fixed amount every round, and each round one member takes ")
	sb.WriteString("the whole pot, rotating in join order until everyone has had a turn. ")
	sb.WriteString("The realm holds the money in escrow and pays out automatically — ")
	sb.WriteString("nobody can redirect, delay or skim a pot.\n\n")
	sb.WriteString("**Circles created:** " + strconv.Itoa(len(circles)) +
		" · **Currently locked in escrow:** " + potlogic.FormatGNOT(LockedUgnot()) + "\n\n")
	if len(circles) == 0 {
		sb.WriteString("No circles yet. Create the first one with `CreateCircle`.\n")
		return sb.String()
	}
	sb.WriteString("| # | Circle | Status | Deposit / round | Members | Round | Paid out |\n")
	sb.WriteString("|---|--------|--------|-----------------|---------|-------|----------|\n")
	for _, c := range circles {
		sb.WriteString("| " + strconv.FormatUint(c.ID, 10) +
			" | [" + c.Name + "](circle/" + strconv.FormatUint(c.ID, 10) + ")" +
			" | " + c.Status +
			" | " + potlogic.FormatGNOT(c.Deposit) +
			" | " + strconv.Itoa(len(c.Members)) + "/" + strconv.Itoa(c.MaxMembers) +
			" | " + strconv.Itoa(c.Round) +
			" | " + potlogic.FormatGNOT(c.TotalPaidOut) + " |\n")
	}
	sb.WriteString("\nNew here? Create a circle with `CreateCircle(name, depositUgnot, maxMembers)`, ")
	sb.WriteString("invite your group to `JoinCircle(id)`, and once the seats fill, ")
	sb.WriteString("everyone calls `Contribute(id)` with `-send <deposit>ugnot` each round.\n")
	return sb.String()
}

func renderCircle(id uint64) string {
	c, err := findCircle(id)
	if err != nil {
		return "# RoundPot\n\nCircle not found."
	}
	var sb strings.Builder
	sb.WriteString("# Circle " + strconv.FormatUint(c.ID, 10) + " — " + c.Name + "\n\n")
	sb.WriteString("**Status:** " + c.Status +
		" · **Deposit:** " + potlogic.FormatGNOT(c.Deposit) + " per member per round" +
		" · **Pot:** " + potlogic.FormatGNOT(potlogic.PotSize(c.Deposit, len(c.Members))) +
		" · **Total paid out:** " + potlogic.FormatGNOT(c.TotalPaidOut) + "\n\n")
	sb.WriteString("**Creator:** `" + string(c.Creator) + "`\n\n")
	if c.Status == potlogic.StatusActive {
		sb.WriteString("**Current round:** " + strconv.Itoa(c.Round) +
			" of " + strconv.Itoa(len(c.Members)) +
			" — this round's pot goes to member #" + strconv.Itoa(c.Round) + ".\n\n")
	}
	sb.WriteString("## Members (join order = payout order)\n\n")
	for i, m := range c.Members {
		line := strconv.Itoa(i+1) + ". `" + string(m) + "`"
		switch {
		case c.Status == potlogic.StatusCompleted || i < c.RoundsDone:
			line += " — received the pot in round " + strconv.Itoa(i+1)
		case c.Status == potlogic.StatusActive && i+1 == c.Round:
			line += " — receives this round's pot"
		}
		if c.Status == potlogic.StatusActive {
			if hasPaid(c, m) {
				line += " · contributed this round ✓"
			} else {
				line += " · contribution pending"
			}
		}
		sb.WriteString(line + "\n")
	}
	sb.WriteString("\n[Back to the board](./)\n")
	return sb.String()
}

// ------------------------------------------------------------------
// Helpers
// ------------------------------------------------------------------

func findCircle(id uint64) (*Circle, error) {
	if id == 0 || id > uint64(len(circles)) {
		return nil, errors.New("circle not found")
	}
	return circles[id-1], nil
}

func isMember(c *Circle, actor address) bool {
	for _, m := range c.Members {
		if m == actor {
			return true
		}
	}
	return false
}

func hasPaid(c *Circle, actor address) bool {
	for _, m := range c.Paid {
		if m == actor {
			return true
		}
	}
	return false
}

// requireUserCaller returns the origin caller's address, requiring a
// direct user call (gnokey maketx call). Realm-to-realm and ephemeral
// `maketx run` callers are rejected: for a payable function they could
// otherwise make OriginSend describe a payment this realm never
// received.
func requireUserCaller(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("only direct user calls (maketx call) are accepted")
	}
	return prev.Address()
}

// originUgnot returns the ugnot amount attached to the current call.
// The envelope must be exactly one coin and it must be ugnot: anything
// else would either strand foreign denoms in the realm or confuse the
// escrow accounting.
func originUgnot() int64 {
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" {
		panic("attach exactly the deposit in ugnot with -send")
	}
	return sent[0].Amount
}
