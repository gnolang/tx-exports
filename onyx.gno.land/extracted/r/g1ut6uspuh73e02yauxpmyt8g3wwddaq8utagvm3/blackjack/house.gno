package blackjack

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	rules "gno.land/p/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/blackjack"
	"gno.land/p/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/coinio"
	"gno.land/r/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/deeds/v2"
)

// What the house does: seal numbers, open and close the table, and manage the bankroll.

const (
	Denom = "ugnot"

	// LowestMinBet is the least the owner can ask for a bet. An answer of the house costs
	// about 0.02 GNOT, so small bets are a favour to the players.
	LowestMinBet = int64(100_000)

	// MaxHands bounds the hands in play. Every move looks through their list, and the house
	// must be able to answer all of them well within RevealBlocks.
	MaxHands = 60

	// One hand may cost the house 1/25 of the bankroll, all hands together a quarter.
	// Checked when a hand is dealt, for its worst case: never on a double or a split.
	HandRiskDivisor  = int64(25)
	TableRiskDivisor = int64(4)

	// MaxOpenBlocks is the longest the table can be opened for at once: about an hour. A
	// house whose program stops is closed after that at the latest.
	MaxOpenBlocks = int64(1_000)

	// MaxTickets bounds the unused tickets. They are read and written as a whole.
	MaxTickets = 40

	// maxRisk is the most a hand can cost the house, in bets: split and both doubled.
	maxRisk = int64(4)
)

var (
	reserved int64 // set aside for hands in play
	inPlay   int64 // of that, what their players have paid in
	staked   int64 // paid in, of finished hands
	paid     int64 // paid out, of finished hands

	tickets    string  // for each: its number in 19 digits and the end of its chain
	sealer     address // who sealed them
	sealedIn   int64   // the deed's epoch then
	firstOurs  int64   // the first ticket they sealed, and so their first hand
	nextTicket int64
	openUntil  int64 // hands are dealt while the height is below this
	floor      int64 // no hand may take the free treasury below this
	minBet     = LowestMinBet
)

// --- the table ---

// Seal adds tickets, each the end of a chain of secret numbers: hex, separated by commas.
// first must be the number of the first new one, so that a house can compute each chain
// from its secret and the ticket's number. Compute them OFF CHAIN. Tickets that somebody
// else sealed, or the same one under another owner, are discarded, and the table is closed
// until [Open].
func Seal(cur realm, first int64, ends string) {
	assertOperator(cur)
	if first != nextTicket {
		panic("the next ticket is number " + itoa(nextTicket))
	}
	if by := cur.Previous().Address(); by != sealer || sealedIn != deeds.Epoch(path) {
		tickets, sealer, sealedIn, firstOurs, openUntil = "", by, deeds.Epoch(path), nextTicket, 0
	}
	list := strings.Split(ends, ",")
	if numTickets()+len(list) > MaxTickets {
		panic("at most " + strconv.Itoa(MaxTickets) + " unused tickets")
	}
	for _, end := range list {
		parse(end)
		tickets += pad(nextTicket) + end
		nextTicket++
	}
	chain.Emit("Sealed", "first", itoa(first), "count", strconv.Itoa(len(list)))
}

// Discard removes all unused tickets. The owner or the operator calls it when the secret
// may have leaked.
func Discard(cur realm) {
	assertOperator(cur)
	tickets = ""
	chain.Emit("Discarded")
}

// ticketLen is the length of a ticket in tickets: 19 digits and 64 hex characters.
const ticketLen = 19 + 64

// numTickets counts the good ones.
func numTickets() int {
	if !sealed() {
		return 0
	}
	return len(tickets) / ticketLen
}

// findTicket returns where a ticket is in tickets, or -1. Tickets are good only while
// whoever sealed them runs the table, and only for the owner they were sealed under.
func findTicket(n int64) int {
	if n < 0 || !sealed() {
		return -1
	}
	want := pad(n)
	for i := 0; i < len(tickets); i += ticketLen {
		if tickets[i:i+19] == want {
			return i
		}
	}
	return -1
}

func sealed() bool { return sealedIn == deeds.Epoch(path) && deeds.CanOperate(path, sealer) }

// takeTicket removes a ticket and returns the end of its chain.
func takeTicket(n int64) string {
	i := findTicket(n)
	if i < 0 {
		panic("this ticket is taken; choose another")
	}
	end := tickets[i+19 : i+ticketLen]
	tickets = tickets[:i] + tickets[i+ticketLen:]
	return end
}

// Open lets hands be dealt for the next blocks, at most MaxOpenBlocks; 0 closes the table.
// The house's program calls it again and again while it runs, so that a table nobody
// answers at does not stay open. Hands in play are not affected.
func Open(cur realm, blocks int64) {
	assertOperator(cur)
	if blocks < 0 || blocks > MaxOpenBlocks {
		panic("blocks must be 0.." + itoa(MaxOpenBlocks))
	}
	openUntil = runtime.ChainHeight() + blocks
	chain.Emit("Opened", "until", itoa(openUntil))
}

// SetFloor sets the free treasury below which no hand may take the house. It bounds what
// anyone can win before the owner looks. Owner only, and not the operator, whose secret
// numbers it guards against.
func SetFloor(cur realm, amount int64) {
	if deeds.Owner(path) != cur.Previous().Address() || consigned() {
		panic("only the deed's owner, and not while the table is consigned")
	}
	if amount < 0 {
		panic("the floor must not be negative")
	}
	floor = amount
	chain.Emit("FloorSet", "floor", itoa(floor))
}

// closed returns why no hand can be dealt now, or "".
func closed() string {
	if consigned() {
		return "the table is for sale; no hands until it is sold or withdrawn"
	}
	if runtime.ChainHeight() >= openUntil {
		return "the table is closed for now"
	}
	if numTickets() == 0 {
		return "the house has no tickets now; try again later"
	}
	if InPlay() >= MaxHands {
		return "the table is full; wait for a hand to finish"
	}
	if silent() {
		return "the house is not answering; try again later"
	}
	return ""
}

// silent reports whether a hand has waited too long for whoever seals the tickets now. Only
// an earlier house can answer the hands it sealed, and it could keep its successor's table
// closed with them.
func silent() bool {
	for i := 0; i < len(waits) && runtime.ChainHeight() >= num(waits[i:i+19])-RevealBlocks+SlowBlocks; i += entryLen {
		// Only the hand's number is read: an earlier house can leave many hands behind, and
		// every deal would pay for reading them whole.
		v := seats.Get(waits[i+19 : i+entryLen]).(string)
		if num(v[:strings.IndexByte(v, '|')]) >= firstOurs {
			return true
		}
	}
	return false
}

func assertOpen() {
	if why := closed(); why != "" {
		panic(why)
	}
}

// --- the bankroll ---

// admit refuses a bet the bankroll cannot cover. The bet itself has already arrived
// and is not part of the bankroll it plays against.
func admit(bet int64) {
	if bet < minBet || bet%2 != 0 {
		panic("a bet is an even number of " + Denom + ", at least " + itoa(minBet))
	}
	if bet > mostFor(Held()-bet) {
		panic("the bankroll cannot cover this bet now")
	}
}

// mostFor returns the highest bet a new hand may have if held is what the table holds.
func mostFor(held int64) int64 {
	bankroll, atRisk := held-inPlay, reserved-inPlay
	most := bankroll / HandRiskDivisor
	if room := bankroll/TableRiskDivisor - atRisk; room < most {
		most = room
	}
	if room := held - reserved - floor; room < most {
		most = room
	}
	if most < 0 {
		return 0
	}
	return most / maxRisk / 2 * 2
}

// Fund adds the attached coins to the bankroll. It is not a deposit: only the owner
// can take coins out.
func Fund(cur realm) {
	from, amount := coinio.Receive(0, cur, Denom)
	chain.Emit("Funded", "from", from.String(), "amount", itoa(amount))
}

// Withdraw pays amount of what is not set aside to the owner. The owner or the operator
// may call it; the coins always go to the owner.
func Withdraw(cur realm, amount int64) {
	assertOperator(cur)
	if amount <= 0 || amount > NetTreasury() {
		panic("amount must be 1.." + itoa(NetTreasury()) + Denom)
	}
	owner := deeds.Owner(path)
	coinio.Payout(0, cur, owner, Denom, amount)
	chain.Emit("Withdrawn", "to", owner.String(), "amount", itoa(amount))
}

// SetRules chooses the number of decks (4, 6 or 8) and whether the dealer takes a card
// on a soft 17, and the smallest bet, for hands dealt from now on. Hands in play keep their
// rules.
func SetRules(cur realm, newDecks int, newHitSoft17 bool, newMinBet int64) {
	assertOperator(cur)
	rules.AssertDecks(newDecks)
	if newMinBet < LowestMinBet {
		panic("the smallest bet must be at least " + itoa(LowestMinBet) + Denom)
	}
	decks, hitSoft17, minBet = newDecks, newHitSoft17, newMinBet
	chain.Emit("RulesSet", "decks", strconv.Itoa(decks), "hitSoft17", strconv.FormatBool(hitSoft17), "minBet", itoa(minBet))
}

func consigned() bool {
	_, _, _, live := deeds.Consignment(path)
	return live
}

func assertOperator(cur realm) {
	if !deeds.CanOperate(path, cur.Previous().Address()) {
		panic("only the deed's owner or operator, and not while the table is consigned")
	}
}
