// Package lastorders_v5 is the Last Orders Tavern, Bellringer's hero demo.
// A landlord opens the bar with a few prepaid rings; the Bell Tower then
// rings "last orders" on a repeating bell. Every ring closes the current
// round, pays the round's pot to one ticket holder, and opens the next
// round, until the prepaid credit runs out or the landlord calls last call.
// Anyone can keep the bar open longer by topping up its tip credit.
package lastorders_v5

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1lvrf0372249rx0tp6wcx4pcekhe2pqxsry8g7e/bellhelper"
	bellringer "gno.land/r/g1lvrf0372249rx0tp6wcx4pcekhe2pqxsry8g7e/bellringer_v4"
)

const (
	TICKET_PRICE     int64 = 10000 // 0.01 GNOT per ticket
	RING_TIP         int64 = 5000  // 0.005 GNOT paid to the keeper per ring
	MaxPrepaidRings        = 48
	MinRoundSeconds  int64 = 60
	MaxRoundSeconds  int64 = 24 * 3600
	MaxTicketsPerRnd       = 500
	roundHistory           = 20
	bellringerPath         = "gno.land/r/g1lvrf0372249rx0tp6wcx4pcekhe2pqxsry8g7e/bellringer_v4"
)

// Round is one round of tickets between two rings of the bell.
type Round struct {
	Number   int
	OpensAt  time.Time
	ClosesAt time.Time
	Tickets  []address
	Pot      int64
	Winner   address
	Status   string // Open, Closed
}

// Bar is the tavern's current (or last) opening.
type Bar struct {
	Name      string
	Landlord  address
	BellID    string
	RoundSecs int64
	Status    string // Open, Closed
	LastCall  bool
	OpenedAt  time.Time
	ClosedAt  time.Time
	Rounds    int
}

var (
	bar   Bar
	round Round
	// past is a fixed ring buffer of the latest roundHistory settled rounds,
	// so closing a round costs the same gas on ring 1 and ring 1000.
	past      [roundHistory]Round
	pastNext  int
	pastCount int
	totals    struct {
		Rounds  int
		Tickets int
		Paid    int64
	}
)

// OpenBar opens the tavern. Attach a multiple of 5000ugnot: each 5000ugnot
// prepays one ring of the "last orders" bell, i.e. one round.
func OpenBar(cur realm, name string, roundSeconds int64) string {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("OpenBar must be called directly by a user")
	}
	if bar.Status == "Open" {
		panic("the bar is already open")
	}
	if !validName(name) {
		panic("name must be 1-40 characters without | [ ] < > ` or line breaks")
	}
	if roundSeconds < MinRoundSeconds || roundSeconds > MaxRoundSeconds {
		panic("rounds must last between 60 seconds and 24 hours")
	}
	prepaid := bellhelper.Attached()
	if prepaid <= 0 || prepaid%RING_TIP != 0 || prepaid/RING_TIP > MaxPrepaidRings ||
		!bellhelper.IsExactUgnot(unsafe.OriginSend(), prepaid) {
		panic("attach 5000ugnot per prepaid round (1 to 48 rounds)")
	}

	// Pull the prepaid rings into this realm's Bell Tower credit with a
	// banker limited to what the landlord attached, then schedule the
	// repeating bell from that credit.
	pay := banker.NewBanker(banker.BankerTypeOriginSend, cur)
	bellringer.DepositCredit(cross(cur), pay, prepaid)
	now := time.Now()
	closes := now.Add(time.Duration(roundSeconds) * time.Second)
	bellID := bellringer.ScheduleRepeatingFromRealm(cross(cur), nil, "Last orders: "+name, closes, roundSeconds, "Close", "", RING_TIP)

	bar = Bar{
		Name: name, Landlord: unsafe.OriginCaller(), BellID: bellID, RoundSecs: roundSeconds,
		Status: "Open", OpenedAt: now,
	}
	openRound(now, closes)
	chain.Emit("BarOpened", "bellID", bellID, "name", name, "prepaidRounds", strconv.FormatInt(prepaid/RING_TIP, 10))
	return bellID
}

// BuyTicket buys one ticket (exactly 10000ugnot) in the current round.
func BuyTicket(cur realm) int {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("BuyTicket must be called directly by a user")
	}
	if bar.Status != "Open" || round.Status != "Open" {
		panic("the bar is closed")
	}
	if !time.Now().Before(round.ClosesAt) {
		panic("last orders have been called for this round; wait for the bell")
	}
	if len(round.Tickets) >= MaxTicketsPerRnd {
		panic("this round is sold out")
	}
	bellhelper.RequireUgnot(TICKET_PRICE)
	buyer := unsafe.OriginCaller()
	round.Tickets = append(round.Tickets, buyer)
	round.Pot += TICKET_PRICE
	totals.Tickets++
	chain.Emit("TicketBought", "round", strconv.Itoa(round.Number), "buyer", buyer.String())
	return round.Number
}

// LastCall lets the landlord close the bar after the current round.
func LastCall(cur realm) {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() || unsafe.OriginCaller() != bar.Landlord {
		panic("only the landlord can call last call")
	}
	if bar.Status != "Open" {
		panic("the bar is closed")
	}
	bar.LastCall = true
	chain.Emit("LastCall", "bellID", bar.BellID)
}

// Close is the bell's target action, called by a keeper when the bell is
// due. It rings the Bell Tower (paying the keeper), settles the round, and
// either opens the next round or closes the bar.
func Close(cur realm) {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("Close must be triggered by a keeper/user transaction")
	}
	if bar.Status != "Open" || round.Status != "Open" {
		panic("the bar is closed")
	}
	now := time.Now()
	if now.Before(round.ClosesAt) {
		panic("it is not closing time yet")
	}

	bell := bellringer.GetBell(bar.BellID)
	expired := bell.Status == bellringer.StatusExpired
	if !expired {
		bellringer.Ring(cross(cur), bar.BellID)
	}
	settleRound(cur, now)

	bell = bellringer.GetBell(bar.BellID)
	switch {
	case expired:
		// Nobody rang within the grace window; the tip came back to us.
		closeBar(cur, now, RING_TIP)
	case bell.Status == bellringer.StatusWaiting && bar.LastCall:
		bellringer.CancelFromRealm(cross(cur), bar.BellID)
		closeBar(cur, now, RING_TIP)
	case bell.Status == bellringer.StatusWaiting:
		openRound(now, bell.DueAt)
	default:
		// Finished: the prepaid credit is spent.
		closeBar(cur, now, 0)
	}
}

func openRound(now time.Time, closes time.Time) {
	bar.Rounds++
	round = Round{Number: bar.Rounds, OpensAt: now, ClosesAt: closes, Tickets: []address{}, Status: "Open"}
}

func settleRound(cur realm, now time.Time) {
	if len(round.Tickets) > 0 {
		winner := round.Tickets[pickWinnerIndex(len(round.Tickets), runtime.ChainHeight())]
		pay(cur, winner, round.Pot)
		round.Winner = winner
		totals.Paid += round.Pot
	}
	round.Status = "Closed"
	round.ClosesAt = now
	totals.Rounds++
	past[pastNext] = round
	pastNext = (pastNext + 1) % roundHistory
	if pastCount < roundHistory {
		pastCount++
	}
	chain.Emit("RoundClosed", "round", strconv.Itoa(round.Number), "winner", round.Winner.String(), "pot", strconv.FormatInt(round.Pot, 10))
}

// closeBar returns the refunded tip and any unspent credit to the landlord.
func closeBar(cur realm, now time.Time, refundedTip int64) {
	credit := bellringer.CreditOf(cur.PkgPath())
	if credit > 0 {
		bellringer.WithdrawCredit(cross(cur), credit)
	}
	if refundedTip+credit > 0 {
		pay(cur, bar.Landlord, refundedTip+credit)
	}
	bar.Status = "Closed"
	bar.ClosedAt = now
	chain.Emit("BarClosed", "bellID", bar.BellID, "returned", strconv.FormatInt(refundedTip+credit, 10))
}

func pay(cur realm, to address, amount int64) {
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin("ugnot", amount)))
}

// pickWinnerIndex is explicitly demo-only: public block height is predictable and
// must never be used as randomness for valuable or adversarial prizes.
func pickWinnerIndex(ticketCount int, entropy int64) int {
	if ticketCount <= 0 {
		return -1
	}
	if entropy < 0 {
		entropy = -entropy
	}
	return int(entropy % int64(ticketCount))
}

func validName(name string) bool {
	if strings.TrimSpace(name) == "" || len(name) > 40 {
		return false
	}
	for i := 0; i < len(name); i++ {
		c := name[i]
		if c < 0x20 || c == 0x7f || c == '|' || c == '[' || c == ']' || c == '<' || c == '>' || c == '`' {
			return false
		}
	}
	return true
}

// PastRounds returns up to n settled rounds, newest first.
func PastRounds(n int) []Round {
	if n > pastCount {
		n = pastCount
	}
	out := make([]Round, 0, n)
	for i := 1; i <= n; i++ {
		out = append(out, past[(pastNext-i+roundHistory)%roundHistory])
	}
	return out
}

// GetBar returns the current (or last) bar opening.
func GetBar() Bar { return bar }

// GetRound returns the current (or last) round.
func GetRound() Round { return round }

// RoundsPlayed returns how many rounds have been settled in total.
func RoundsPlayed() int { return totals.Rounds }
