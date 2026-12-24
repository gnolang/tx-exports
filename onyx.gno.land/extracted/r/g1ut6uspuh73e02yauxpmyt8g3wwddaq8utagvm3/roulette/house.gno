package roulette

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/coinio"
	"gno.land/r/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/deeds/v2"
)

// What the house does: seal numbers, open and close the table, and manage the bankroll.

const (
	Denom = "ugnot"

	// One spin may cost the house 1/25 of the bankroll, all seats together a quarter. A seat
	// gets at most a quarter of what is left of that, so that a few players do not take it all.
	SpinRiskDivisor  = int64(25)
	TableRiskDivisor = int64(4)
	ShareDivisor     = int64(4)

	// MaxOpenBlocks is the longest the table can be opened for at once: about an hour. A
	// house whose program stops is closed after that at the latest.
	MaxOpenBlocks = int64(1_000)

	// MaxTickets bounds the unused tickets. They are read and written as a whole.
	MaxTickets = 40

	// MostMinSpin bounds what the owner can ask for a spin at least.
	MostMinSpin = int64(1_000_000_000)
)

var (
	reserved int64 // set aside: limits, what running spins can bring, and bonds
	theirs   int64 // of that, what the players have paid in
	staked   int64 // played, in spins that are over
	paid     int64 // paid out for them

	tickets    string  // for each: its number in 19 digits and the end of its chain
	sealer     address // who sealed them
	sealedIn   int64   // the deed's epoch then
	firstOurs  int64   // the first ticket they sealed
	goodFrom   int64   // tickets before this one were discarded
	nextTicket int64
	openUntil  int64 // players can sit down while the height is below this
	floor      int64 // no seat may take the free treasury below this
	minSpin    = int64(100_000)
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

// Discard removes all unused tickets, and seats taken with earlier ones get no new limit: they
// end with the spin that is running, or the one they may still play. The owner or the operator calls it when the secret may have leaked.
func Discard(cur realm) {
	assertOperator(cur)
	tickets, goodFrom = "", nextTicket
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

// ours reports whether the present house sealed a seat's ticket and has not discarded since.
func ours(id int64) bool { return id >= firstOurs && id >= goodFrom && sealed() }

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

// Open lets players sit down for the next blocks, at most MaxOpenBlocks; 0 closes the table:
// nobody sits down, and every seat ends with its current spin. The house's program calls it
// again and again while it runs, so that a table nobody answers at does not stay open.
func Open(cur realm, blocks int64) {
	assertOperator(cur)
	if blocks < 0 || blocks > MaxOpenBlocks {
		panic("blocks must be 0.." + itoa(MaxOpenBlocks))
	}
	openUntil = runtime.ChainHeight() + blocks
	chain.Emit("Opened", "until", itoa(openUntil))
}

// SetFloor sets the free treasury below which no seat may take the house. It bounds what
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

// closed returns why no seat goes on after its spin, or "".
func closed() string {
	if consigned() {
		return "the table is for sale; nobody can sit down until it is sold or withdrawn"
	}
	if runtime.ChainHeight() >= openUntil {
		return "the table is closed for now"
	}
	return ""
}

// noSeat returns why nobody can sit down now, or "".
func noSeat() string {
	if why := closed(); why != "" {
		return why
	}
	if numTickets() == 0 {
		return "the house has no tickets now; try again later"
	}
	if strings.Count(index, "+") >= Seats {
		return "the table is full; wait for a seat"
	}
	// Only spins of the present house count: an earlier one could keep its successor's table
	// closed with its own.
	for i, x := range slots {
		if x.is(Spinning) && runtime.ChainHeight() >= x.due()-RevealBlocks+SlowBlocks && ours(num(index[i*entryLen+1:i*entryLen+20])) {
			return "the house is not answering; try again later"
		}
	}
	return ""
}

func assertOpen() {
	if why := noSeat(); why != "" {
		panic(why)
	}
}

// --- the bankroll ---

// room returns the limit a seat gets now if held is what the table holds. Below the smallest
// spin, or below zero, it is worth nothing.
func room(held int64) int64 {
	bankroll, atRisk := held-theirs, reserved-theirs
	most := bankroll / SpinRiskDivisor
	if x := (bankroll/TableRiskDivisor - atRisk) / ShareDivisor; x < most {
		most = x
	}
	if x := held - reserved - floor; x < most {
		most = x
	}
	return most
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

// SetRules chooses the smallest spin. A seat keeps the one it had until its next result.
func SetRules(cur realm, newMinSpin int64) {
	assertOperator(cur)
	if newMinSpin < Chip || newMinSpin > MostMinSpin || newMinSpin%Chip != 0 {
		panic("the smallest spin must be " + itoa(Chip) + ".." + itoa(MostMinSpin) + Denom + " in whole chips")
	}
	minSpin = newMinSpin
	chain.Emit("RulesSet", "minSpin", itoa(minSpin))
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
