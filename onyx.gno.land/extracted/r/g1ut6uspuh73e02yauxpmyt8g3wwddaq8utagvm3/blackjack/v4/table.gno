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

// The owner's side: open and close the table, choose the terms, and manage the bankroll. None of it can touch
// a hand that has been placed.

const (
	Denom = "ugnot"

	// One hand may cost the house 1/25 of the bankroll, all together a quarter. A hand may take
	// at most a quarter of what is left of that, so that a few players do not take it all.
	RiskDivisor      = int64(25)
	TableRiskDivisor = int64(4)
	ShareDivisor     = int64(4)

	// MostMinBet bounds what the owner can ask for at least.
	MostMinBet = int64(1_000_000_000)

	// maxRisk is the most a hand can cost the house, in bets: split and both doubled.
	maxRisk = int64(4)
)

const (
	shut   = "the table is closed for now"
	noRoom = "the bankroll cannot cover another hand now"
	full   = "every place is taken; settle one that is over, or end the turns whose time is over"
)

var (
	path string  // this realm's own path, as registered in deeds
	self address // this realm's coin address

	open      = true
	reserved  int64 // set aside: the most that what is on the table can bring
	theirs    int64 // of that, what the players have paid in
	staked    int64 // played, in what is over
	paid      int64 // paid out for it
	results   int64
	height    int64 // the block that taken is about
	taken     int64 // what it has put at risk
	floor     int64 // nothing on the table may take the free treasury below this
	minBet    = int64(100_000)
	decks     = 6
	hitSoft17 = false
)

// Open lets players bet. A new table is open. Owner or operator, also during a sale.
func Open(cur realm) {
	assertRunner(cur)
	open = true
	chain.Emit("Opened", "by", cur.Previous().Address().String())
}

// Close refuses new bets until somebody opens the table again. What is on it goes on. Owner or operator, also during a sale.
func Close(cur realm) {
	assertRunner(cur)
	open = false
	chain.Emit("Closed", "by", cur.Previous().Address().String())
}

// SetRules chooses the smallest bet, the decks and whether the dealer takes a card on a soft 17, for new hands. Not during a sale.
func SetRules(cur realm, newMinBet int64, newDecks int, newHitSoft17 bool) {
	assertOperator(cur)
	if newMinBet < 2 || newMinBet > MostMinBet || newMinBet%2 != 0 {
		panic("the smallest bet must be an even number, 2.." + itoa(MostMinBet) + Denom)
	}
	rules.AssertDecks(newDecks)
	minBet, decks, hitSoft17 = newMinBet, newDecks, newHitSoft17
	chain.Emit("RulesSet", "minBet", itoa(minBet), "decks", strconv.Itoa(decks), "hitSoft17", strconv.FormatBool(hitSoft17))
}

// SetFloor sets the free treasury below which the table takes no hand. Owner only, and not during a sale.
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

// room returns what one more hand may cost the house if held is what the table holds. Zero or less is nothing.
func room(held int64) int64 {
	bankroll, atRisk := held-theirs, reserved-theirs
	most := bankroll / RiskDivisor
	if x := (bankroll/TableRiskDivisor - atRisk) / ShareDivisor; x < most {
		most = x
	}
	if x := held - reserved - floor; x < most {
		most = x
	}
	return most
}

// take puts risk, what one more hand may cost the house, on the account of this block. All that one block takes on may cost no more than the largest
// single hand: if the block is late, those in it may know the cards, and this is what they can win with new hands.
func take(risk, held int64) {
	if h := runtime.ChainHeight(); h != height {
		height, taken = h, 0
	}
	if taken += positive(risk); taken > (held-theirs)/RiskDivisor {
		panic("others have just bet as much as one block can take; try again in a few seconds")
	}
}

func positive(n int64) int64 {
	if n < 0 {
		return 0
	}
	return n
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
	if who := cur.Previous().Address(); who != deeds.Owner(path) && who != deeds.Operator(path) {
		panic("only the deed's owner or operator")
	}
}

func assertCurrent(_ int, rlm realm) {
	if !rlm.IsCurrent() {
		panic("this needs the current realm")
	}
}

// --- places ---

// Places is how many bets can be on the table. Each place is stored by itself and written over and over, so that
// the table does not grow. Whoever brings a number pays the network for settling every bet that waits for it.
const Places = 40

// A place stores one bet as one string.
type place struct{ v string }

// index says for each place, in entryLen letters: its state, in 19 digits what it waits for or, if it is over, its rank in
// the order of ending, and the number of its bet in 19 digits. Its length never changes.
var (
	places [Places]*place
	index  string
	nextID int64
)

const (
	entryLen = 1 + 19 + 19
	isOver   = "-"
	isWaits  = "+"
)

func initPlaces() {
	for i := range places {
		places[i] = &place{}
	}
	index = strings.Repeat(isOver+strings.Repeat("0", entryLen-1), Places)
}

func stateAt(i int) string { return index[i*entryLen : i*entryLen+1] }
func forAt(i int) int64    { return num(index[i*entryLen+1 : i*entryLen+20]) }
func idAt(i int) int64     { return num(index[i*entryLen+20 : (i+1)*entryLen]) }

// write stores what a place holds, and in the index its state and what it waits for.
func write(i int, state string, waitsFor, id int64, v string) {
	index = index[:i*entryLen] + state + pad(waitsFor) + pad(id) + index[(i+1)*entryLen:]
	places[i].v = v
}

// free returns the place whose hand has been over for longest, so that the latest results stay to be seen; or -1 if every place is taken.
func free() int {
	best, oldest := -1, int64(0)
	for i := 0; i < Places; i++ {
		if stateAt(i) != isOver {
			continue
		}
		if places[i].v == "" {
			return i
		}
		if n := forAt(i); best < 0 || n < oldest {
			best, oldest = i, n
		}
	}
	return best
}

// waitingFor returns the places whose bets wait for a draw.
func waitingFor(round int64) (out []int) {
	want := isWaits + pad(round)
	for i := 0; i < Places; i++ {
		if index[i*entryLen:i*entryLen+20] == want {
			out = append(out, i)
		}
	}
	return out
}

// find returns the place of a bet that is on the table.
func find(id int64) int {
	for i := 0; i < Places; i++ {
		if stateAt(i) != isOver && idAt(i) == id {
			return i
		}
	}
	panic("number " + itoa(id) + " is not on the table")
}

func pad(n int64) string {
	s := itoa(n)
	return strings.Repeat("0", 19-len(s)) + s
}

func itoa(n int64) string { return strconv.FormatInt(n, 10) }

func num(s string) int64 {
	n, err := strconv.ParseInt(s, 10, 64)
	if err != nil {
		panic(err)
	}
	return n
}

// --- views ---

func Path() string       { return path }
func Address() address   { return self }
func Held() int64        { return coinio.HeldAt(self, Denom) }
func Reserved() int64    { return reserved }
func Liabilities() int64 { return reserved }
func NetTreasury() int64 { return Held() - reserved }
func Staked() int64      { return staked }
func Paid() int64        { return paid }
func Floor() int64       { return floor }

// Waiting returns how many bets are on the table.
func Waiting() int64 {
	n := int64(0)
	for i := 0; i < Places; i++ {
		if stateAt(i) != isOver {
			n++
		}
	}
	return n
}

// closed returns why a bet would be refused now, or "". Settling something first can change it.
func closed() string {
	switch {
	case !open:
		return shut
	case Waiting() == Places:
		return full
	case room(Held()) < least():
		return noRoom
	}
	return ""
}

// common is the part of JSON that all three games share: see there.
func common() string {
	return `"path":` + strconv.Quote(path) + `,"address":"` + self.String() +
		`","held":` + itoa(Held()) + `,"reserved":` + itoa(reserved) + `,"staked":` + itoa(staked) + `,"paid":` + itoa(paid) +
		`,"closed":` + strconv.Quote(closed()) + `,"open":` + strconv.FormatBool(open) + `,"forSale":` + strconv.FormatBool(consigned()) +
		`,"floor":` + itoa(floor) + `,"minBet":` + itoa(minBet) + `,"room":` + itoa(room(Held())) +
		`,"placed":` + itoa(nextID) + `,"finished":` + itoa(results) + `,"waiting":` + itoa(Waiting()) +
		`,"wait":` + itoa(Wait) + `,"proven":` + itoa(proven) + `,"time":` + itoa(now()) + `,"height":` + itoa(runtime.ChainHeight()) +
		`,"owner":"` + deeds.Owner(path).String() + `","epoch":` + itoa(deeds.Epoch(path))
}

// commonText is the part of Render that all three games share.
func commonText() string {
	out := "No program and no person of the house takes part. Every result follows from a public random number of [drand](https://drand.love) that was still 40 seconds away by the clock of the chain when the bet was recorded, and this contract checks it by itself.\n\n"
	out += "- owner: " + deeds.Owner(path).String() + "\n"
	if why := closed(); why != "" {
		out += "- **no bets now: " + why + "**\n"
	}
	if consigned() {
		out += "- **for sale**: the game goes on, and nothing can be withdrawn or changed\n"
	}
	return out + "- the least: " + itoa(minBet) + Denom + "\n- one more may cost the house: " + itoa(room(Held())) + Denom +
		"\n- bankroll held: " + itoa(Held()) + Denom + "\n- set aside for " + itoa(Waiting()) + " on the table: " + itoa(reserved) + Denom +
		"\n- net treasury: " + itoa(NetTreasury()) + Denom +
		"\n- finished: " + itoa(results) + ", " + itoa(staked) + Denom + " played, " + itoa(paid) + Denom + " paid out\n"
}
