package blackjack

import (
	"chain"
	"strconv"
	"strings"

	rules "gno.land/p/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/blackjack"
	"gno.land/p/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/coinio"
	"gno.land/r/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/deeds/v2"
)

// What the house does besides accepting and answering: open and close the table, set the fee and
// the rules, and manage the bankroll.

const (
	Denom = "ugnot"

	// One hand may cost the house 1/25 of the bankroll, all seats together a quarter. A seat
	// gets at most a quarter of what is left of that, so that a few players do not take it all.
	HandRiskDivisor  = int64(25)
	TableRiskDivisor = int64(4)
	ShareDivisor     = int64(4)

	// maxRisk is the most a hand can cost the house, in bets: split and both doubled.
	maxRisk = int64(4)

	// LowestMinBet and MostMinBet bound what the owner can ask for a bet at least.
	LowestMinBet = int64(10_000)
	MostMinBet   = int64(1_000_000_000)

	// MostFee bounds the fee of an answer.
	MostFee = int64(1_000_000)
)

const (
	noRoom = "the bankroll cannot cover another seat now"
	full   = "the table is full; wait for a seat"
)

var (
	reserved int64 // set aside: limits, what hands in play can bring, bonds, and fees not earned yet
	theirs   int64 // of that, what the players have paid in
	staked   int64 // paid in, in hands that are over
	paid     int64 // paid out for them

	house  address // who opened the table; "" when it is closed
	housed int64   // the deed's epoch then
	closer address // who closed it last; "" while it is open
	shift  int64   // how often it has been opened or closed: a seat goes on only in the shift that accepted it

	fee    = int64(32_000) // of one answer. Below a bankroll of about 1,000 GNOT no bet that fits earns the house what the answers of a hand cost
	floor  int64           // no seat may take the free treasury below this
	minBet = int64(500_000)

	decks     = 6
	hitSoft17 = false
)

// --- the table ---

// Open lets players ask for seats until [Close], and makes the caller the one who accepts them. It
// is needed once, not again and again: without somebody who accepts, nobody can play. seen is the shift
// that the caller saw in [JSON]: if the table has been opened or closed since, this is refused, so that a program
// never opens a table in the moment in which its owner closes it. Seats of before end with their next result.
func Open(cur realm, seen int64) {
	assertRunner(cur)
	if seen != shift {
		panic("the table has been opened or closed since: this is shift " + itoa(shift) + ", not " + itoa(seen))
	}
	house, housed, closer = cur.Previous().Address(), deeds.Epoch(path), ""
	shift++
	chain.Emit("Opened", "by", house.String())
}

// Close ends that. Nobody is accepted, and every seat ends with its next result, also if the table
// is opened again before. The house's program does not open a table again that its owner has closed, until it is
// started anew. If the table is closed already, only the owner's call changes anything: then the table counts as closed by them. An operator
// can open it again: to prevent that, remove the operator as well. During a sale the owner must end the sale first: until then the deed is locked, and
// so is the operator.
//
// After a leaked secret this is what counts, not removing the operator: one who is appointed again finds the table
// open as it was. Also during a sale.
func Close(cur realm) {
	assertRunner(cur)
	by := cur.Previous().Address()
	if house == "" && by != deeds.Owner(path) {
		return
	}
	house, closer = "", by
	shift++
	chain.Emit("Closed", "by", closer.String())
}

// isOpen reports whether whoever opened the table still runs it, for the owner of that time. A sale does not
// close it before the deed passes on.
func isOpen() bool {
	return housed == deeds.Epoch(path) && runs(house)
}

// runs reports whether who may run the table: the owner or the operator, also while the deed is consigned.
func runs(who address) bool {
	return who != "" && (who == deeds.Owner(path) || who == deeds.Operator(path))
}

// closed returns why nobody can be seated, or "".
func closed() string {
	if !isOpen() {
		return "the table is closed for now"
	}
	return ""
}

// noSeat returns why asking for a seat is of no use now, or "", and else about the limit it would get: a player's own old seat is not known here.
// Up to [Clears] seats whose time is over do not count, because whoever asks ends them. Hands whose player must move do.
func noSeat() (why string, limit int64) {
	if why := closed(); why != "" {
		return why, 0
	}
	taken, held, set := strings.Count(index, "+"), Held(), reserved
	for _, i := range clearable(-1) {
		s := load(i)
		set -= s.limit
		if s.state == Waits { // it is paid as won
			held -= s.game.Concede() - s.game.Paid()
			set -= s.game.Reserve() - s.game.Paid()
		} else if s.state == Ready && s.step == 0 { // the house keeps the bond
			held += s.bond
		}
		taken--
	}
	if taken >= Seats {
		return full, 0
	}
	if limit = room(held, set); limit < minBet*maxRisk {
		return noRoom, 0
	}
	return "", limit
}

// SetFee sets what a player pays for one answer of the house, 0 to [MostFee]. It holds for new
// asks, and for seats from their next result on. Not during a sale.
func SetFee(cur realm, newFee int64) {
	assertOperator(cur)
	if newFee < 0 || newFee > MostFee {
		panic("the fee must be 0.." + itoa(MostFee) + Denom)
	}
	fee = newFee
	chain.Emit("FeeSet", "fee", itoa(fee))
}

// SetRules chooses the number of decks (4, 6 or 8), whether the dealer takes a card on a soft 17, and the
// smallest bet, for new asks, and for seats from their next hand on. Not during a sale.
func SetRules(cur realm, newDecks int, newHitSoft17 bool, newMinBet int64) {
	assertOperator(cur)
	rules.AssertDecks(newDecks)
	if newMinBet < LowestMinBet || newMinBet > MostMinBet || newMinBet%2 != 0 {
		panic("the smallest bet must be an even number, " + itoa(LowestMinBet) + ".." + itoa(MostMinBet) + Denom)
	}
	decks, hitSoft17, minBet = newDecks, newHitSoft17, newMinBet
	chain.Emit("RulesSet", "decks", strconv.Itoa(decks), "hitSoft17", strconv.FormatBool(hitSoft17), "minBet", itoa(minBet))
}

// SetFloor sets the free treasury below which no seat may take the house. It bounds what
// anyone can win before the owner looks. Owner only, and not the operator, whose secret
// numbers it guards against. Not during a sale.
func SetFloor(cur realm, amount int64) {
	if deeds.Owner(path) != cur.Previous().Address() || consigned() {
		panic("only the deed's owner, and not while the game is for sale")
	}
	if amount < 0 {
		panic("the floor must not be negative")
	}
	floor = amount
	chain.Emit("FloorSet", "floor", itoa(floor))
}

// --- the bankroll ---

// room returns the limit a seat gets now if held is what the table holds and set what is set
// aside. Below the worst of the smallest bet, or below zero, it is worth nothing.
func room(held, set int64) int64 {
	bankroll, atRisk := held-theirs, set-theirs
	most := bankroll / HandRiskDivisor
	if x := (bankroll/TableRiskDivisor - atRisk) / ShareDivisor; x < most {
		most = x
	}
	if x := held - set - floor; x < most {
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
// may call it; the coins always go to the owner. Not during a sale.
func Withdraw(cur realm, amount int64) {
	assertOperator(cur)
	if amount <= 0 || amount > NetTreasury() {
		panic("amount must be 1.." + itoa(NetTreasury()) + Denom)
	}
	owner := deeds.Owner(path)
	coinio.Payout(0, cur, owner, Denom, amount)
	chain.Emit("Withdrawn", "to", owner.String(), "amount", itoa(amount))
}

func consigned() bool {
	_, _, _, live := deeds.Consignment(path)
	return live
}

// assertOperator guards the bankroll and the terms, which a sale locks.
func assertOperator(cur realm) {
	if !deeds.CanOperate(path, cur.Previous().Address()) {
		panic("only the deed's owner or operator, and not while the game is for sale")
	}
}

// assertRunner guards what goes on during a sale.
func assertRunner(cur realm) {
	if !runs(cur.Previous().Address()) {
		panic("only the deed's owner or operator")
	}
}
