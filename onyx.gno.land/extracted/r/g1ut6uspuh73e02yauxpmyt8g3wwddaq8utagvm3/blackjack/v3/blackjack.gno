// Realm blackjack is a blackjack table where the house and the player make every card
// together, so that neither can choose it or know it beforehand. TEST TOKENS ONLY.
//
// This is the third version. An empty table costs nothing, and the game can be sold while people play: a sale does not close the table. The house needs a transaction for every answer, and the player who needs
// the answer pays a fee for it, unless the house gives it away. And a hand needs one approval less, because bet and text go together.
//
// # Where the cards come from
//
// No deck is ever shuffled, because then somebody would know its order. For every seat the
// house seals a chain of secret numbers, by publishing only its end:
//
//	n(500), n(499) = sha256(n(500)), ..., n(0) = sha256(n(1))
//
// A player adds a random text of their own to the bet, and again to every move. Only then does the
// house show its next number; the contract checks that it is the sealed one. The cards follow
// from both: the house had fixed its number before the player's text existed, and the player
// chose the text without knowing the number. Each remaining card of the shoe is equally
// likely.
//
//	value  = the house's number
//	domain = "cosmicbull/blackjack|" path "|" seat "|" hand "|" log
//
// The log holds the hand's moves and texts so far, see [seat.note]. The packages cards
// and blackjack say how a card follows and what the rules are. The chain's Cards events have
// every number and log, so anyone can replay a hand.
//
// # Why the house cannot stop a bet
//
// A text is public before it is recorded. A house that saw it with the bet could compute the cards
// and refuse the bad ones. So it cannot refuse: when a player is seated, and again with every
// result, the contract sets aside the most the NEXT hand may cost, its limit, and writes the fee, the
// smallest bet and the rules into the seat. [Bet] and [Act] look at nothing but the player's own
// seat. Closing or selling the table, a new fee, new rules and other players do not touch them.
//
// # A seat
//
//	Ask(smallest bet, decks, soft 17) the bond and the fee are attached
//	Accept(player, seat, end)         the house seals this seat's numbers: a limit
//	Bet(seat, step, bet, text)        the bet and the fee are attached
//	Reveal(player, seat, n)           the house's number: cards, and payment if they end the hand
//	Act(seat, step, move, text)       the player's move, answered by the next Reveal
//	Bet, ...                          until the player leaves or stops
//
// One number supplies every card up to the player's next decision, and the dealer's whole
// hand when none is left.
//
// By accepting, the house shows that it is there. A house that is not there accepts nobody, and
// after AskBlocks the player takes everything back. Until then only the house can end the ask, from
// then on only the others: so neither can make the other's transaction fail.
//
// After a hand the seat gets a new limit, from the bankroll as it is then. It ends instead
// when the table has been opened, closed or sold since the seat was accepted, when whoever opened it may not run it any more, when the answer came after its time, when the bankroll
// cannot cover another hand, when the fee has risen above half of the seat's bond, or when the chain has too few
// numbers left for the longest hand.
//
// # When time is over
//
// Anyone may call [Timeout] then, and [Ask] does it for the player's own old seat and up to three others, those that hold coins of the house first, but not for hands whose player must move. An ask nobody accepted goes back. A player
// who does not bet loses the seat, and with it the bond if they never bet: a seat keeps coins
// aside that others could play for. Who does not move stands; the bond pays the house two fees, for that and for the last answer, and
// the seat ends with it. And a house that dislikes a card gains nothing by keeping silent: the player is paid
// as if every hand still in play had won, or as for a natural if there were no cards yet, and gets the fee and the bond. No
// hidden card is worth more.
//
// # Money
//
//	NetTreasury = Held - Reserved
//
// Reserved holds the limit of every seat that may bet, for every hand in play what was paid in
// and the most the house can still lose on it, the bonds, and the fees not yet earned. A later step of a hand never needs more
// than what is set aside plus what the player adds. The owner can withdraw only the
// rest. It is reported to deeds, so a marketplace can see it.
//
// The fee of an answer goes to the address that accepted the seat, whoever sends the answer.
//
// # A sale
//
// While the deed is consigned to a marketplace the game goes on as usual, and nothing can be withdrawn and no term changed: not
// the fee, the rules or the floor. The owner of before and their operator can still open and close the table and answer.
//
// So NetTreasury moves during a sale: by what players win and lose, and by what is set aside for seats, up to a
// quarter of the bankroll. AND THE SELLER HAS THE SECRET NUMBERS: they can win from their own table. A buyer is safe only
// if the purchase itself is refused below an amount that the buyer names. The marketplace nile/v2 does that: name the least you
// accept, and pay for no more than that. If seats hold too much just then, the purchase is refused and nothing is paid: try again.
//
// When the deed passes on, no seat gets a new limit. A seat that has one can still play one hand, and a hand in play is still
// played to its end or paid as won, or, if its player has left, ended with [Timeout] and keeps its coins set aside until then; all out of what was reserved before. So from the purchase on
// NetTreasury cannot fall before the new owner opens the table, which they do with a secret of their own. What the seller leaves
// unanswered costs the new owner nothing that they had counted; and of what is set aside they should count nothing. A new owner who
// waits [AskBlocks] before they open is asked for no seat at the seller's terms.
//
// # Limits to know
//
// WHOEVER HAS THE HOUSE'S SECRET NUMBERS CAN WIN EVERY HAND, by trying texts until the
// cards suit them. That costs the bankroll, not the players. Keep the secret on one machine,
// and set a floor with [SetFloor] before you open. If the secret may have leaked, stop the program
// and call [Close]: no seat from before gets a new limit. But each may still play one hand with the limit it
// has: up to a quarter, in all, of the bankroll from which these limits were given.
//
// USE A RANDOM TEXT, and bet only when the last result is recorded.
//
// # Storage
//
// The chain takes a deposit for what a transaction stores and gives it to whoever frees it.
// Only the 24 places are stored, each written over and over. What a bet or a move adds is paid by its player.
package blackjack

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"

	rules "gno.land/p/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/blackjack"
	"gno.land/p/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/cards"
	"gno.land/p/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/coinio"
	"gno.land/r/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/deeds/v2"
)

const (
	// Seats is how many players can sit. Each seat is stored by itself, so that what others
	// do at the table does not make a move dearer.
	Seats = 24

	// LeastBond is attached with an ask, or three fees if that is more. It comes back when the seat ends,
	// unless the house accepted and the player never bet; and a player who lets the time of a move pass loses two fees of it.
	LeastBond = int64(100_000)

	// MaxNumbers is how many numbers a chain has after its end, and LongestHand how many of them
	// one hand can take at most, with some to spare.
	MaxNumbers  = int64(500)
	LongestHand = int64(40)

	// AskBlocks is how long only the house can end an ask: about a minute.
	AskBlocks = int64(20)

	// IdleBlocks is how long a player may take to bet or to move: about six minutes.
	IdleBlocks = int64(100)

	// RevealBlocks is how long the house may take to show a number: about 12 minutes,
	// enough to restart its program.
	RevealBlocks = int64(200)

	// Clears is how many seats whose time is over an [Ask] ends for others.
	Clears = 3

	// A player's text is 16 to 64 random letters or digits.
	MinTextLen = 16
	MaxTextLen = 64
)

// The states of a seat.
const (
	Asked = "asked" // the house may accept
	Ready = "ready" // the player may bet
	Waits = "waits" // the house must answer
	Turn  = "turn"  // the player must move
	Over  = "over"
)

// A slot stores one seat as one string: the first letter of its state, its due height in 19
// digits, and then every field.
type slot struct{ v string }

func (x *slot) is(state string) bool { return x.v != "" && x.v[0] == state[0] }

func (x *slot) due() int64 { return num(x.v[1:20]) }

// late reports whether the time of a taken seat is over.
func (x *slot) late() bool {
	return x.v != "" && !x.is(Over) && runtime.ChainHeight() >= x.due()
}

// clears reports whether an [Ask] ends the seat. Not a hand whose player has gone: that stands and waits for
// the house, so it frees no place. The house's program, or anybody else, calls [Timeout] for it.
func (x *slot) clears() bool { return x.late() && !x.is(Turn) }

// A seat is a player's place at the table.
type seat struct {
	player address
	id     int64       // never used again
	state  string      // Asked, Ready, Waits, Turn or Over
	step   int64       // bets and moves made so far; each must name it
	hands  int64       // hands begun so far
	shown  int64       // numbers of the chain that the house has shown
	at     int64       // height of the last Accept or result: a bet comes later
	due    int64       // height from which Timeout ends the state
	house  address     // who opened the table, accepts, and gets the fees
	shift  int64       // the opening of the table in which that was
	number string      // the house's last number, first the end of the chain; hex
	limit  int64       // ready: the most the next hand may cost the house
	least  int64       // the smallest bet
	fee    int64       // of one answer
	bond   int64       // 0 once it is over
	decks  int         // for the next hand
	soft17 bool        // for the next hand: the dealer takes a card on a soft 17
	gone   bool        // the player let the time of a move pass, or the house answered late: the seat ends with this hand
	log    string      // of the hand in play, or of the last one
	game   *rules.Game // the same; nil before the first
	how    string      // the last hand "finished" or was "conceded"; "" while it is in play
	payout int64       // of the last hand
}

var (
	path string  // this realm's own path, as registered in deeds
	self address // this realm's coin address

	slots [Seats]*slot
	// index says who sits where: for each slot '+' if the seat is taken or '-', its number in
	// 19 digits and its player's address. Its length never changes.
	index string

	nextSeat int64
	results  int64 // hands that are over
)

const entryLen = 1 + 19 + 40

func init(cur realm) {
	path = cur.PkgPath()
	self = cur.Address()
	for i := range slots {
		slots[i] = &slot{}
	}
	index = strings.Repeat("-"+strings.Repeat("0", entryLen-1), Seats)
	owner := unsafe.OriginCaller()
	if owner == "" {
		// Only under `gno test`: on chain a deployment always has a creator.
		owner = chain.PackageAddress(path + "#unowned")
	}
	deeds.Register(cross(cur), owner)
}

// --- players ---

// Ask asks for a seat and returns its number. Attach exactly the [Bond] and the [Fee] together. mostLeast,
// wantDecks and wantHitSoft17 are the smallest bet and the rules the player saw: the ask is refused if the
// house has raised the one or changed the others since. All of them and the fee hold for the first hand, whatever
// the house changes meanwhile. Not while the player has a seat, unless its time is over; and not in a
// hand that waits for their move: call [Timeout] for that first, and wait until the hand is answered or paid.
func Ask(cur realm, mostLeast int64, wantDecks int, wantHitSoft17 bool) int64 {
	player, amount := coinio.Receive(0, cur, Denom)
	if amount != Bond()+fee {
		panic("attach exactly the bond and the fee: " + itoa(Bond()+fee) + Denom)
	}
	if minBet > mostLeast {
		panic("the smallest bet is " + itoa(minBet) + Denom + " now; look at it again")
	}
	if wantDecks != decks || wantHitSoft17 != hitSoft17 {
		panic("the rules have changed; look at them again")
	}
	if why := closed(); why != "" {
		panic(why)
	}
	theirs += amount
	reserved += amount
	own := find(player)
	if own >= 0 && slots[own].clears() {
		load(own).timeout(0, cur, own)
	}
	for _, i := range clearable(own) {
		load(i).timeout(0, cur, i)
	}
	if room(Held(), reserved) < minBet*maxRisk {
		panic(noRoom)
	}
	i := place(player)
	s := &seat{player: player, id: nextSeat, state: Asked, due: runtime.ChainHeight() + AskBlocks,
		house: house, number: strings.Repeat("0", 64), least: minBet, fee: fee, bond: amount - fee, decks: decks, soft17: hitSoft17}
	nextSeat++
	s.save(i)
	deeds.Report(cross(cur), reserved)
	chain.Emit("Asked", "seat", itoa(s.id), "player", player.String(), "fee", itoa(s.fee))
	return s.id
}

// Bet begins a hand. Attach the bet and the seat's fee together. seat is the caller's seat and step the number of bets and moves it has
// had, as [SeatJSON] shows them, so that a late transaction can never play twice. text is new
// randomness of the player's own.
//
// It is accepted whenever the seat is ready and a hand for this bet can cost the house no more than the
// seat's limit, which is four bets. Nothing else is looked at: see the package comment.
func Bet(cur realm, seat, step, bet int64, text string) {
	player, amount := coinio.Receive(0, cur, Denom)
	i, s := mustSeat(player, seat)
	if s.state != Ready {
		panic("this seat is not ready for a bet")
	}
	s.assertStep(step)
	now := runtime.ChainHeight()
	if now <= s.at {
		panic("bet in a later block: a text that is public too early lets the house refuse it")
	}
	assertText(text)
	if bet < s.least || bet%2 != 0 {
		panic("a bet is an even number of " + Denom + ", at least " + itoa(s.least))
	}
	if amount != bet+s.fee {
		panic("attach exactly the bet and the fee of " + itoa(s.fee) + Denom)
	}
	if bet > s.limit/maxRisk {
		panic("the highest bet of this seat is " + itoa(s.limit/maxRisk/2*2) + Denom)
	}

	reserved -= s.limit
	s.limit = 0
	s.game, s.log, s.how, s.payout = rules.New(bet, s.decks, s.soft17), "", "", 0
	reserved += s.game.Reserve() + s.fee
	theirs += bet + s.fee
	s.hands++
	s.waits()
	s.note("bet", text)
	s.save(i)
	deeds.Report(cross(cur), reserved)
}

// Act makes the caller's move: "hit", "stand", "double" or "split". seat and step are as for [Bet]. Attach the seat's fee,
// and for a double or a split a second bet of exactly the same size with it. A stand on the first of two hands
// needs no answer of the house, unless the second is finished already: attach nothing. text is new randomness of the player's own.
func Act(cur realm, seat, step int64, move, text string) {
	i, s := mustSeat(cur.Previous().Address(), seat)
	if s.state != Turn {
		panic("wait for the cards")
	}
	s.assertStep(step)
	assertText(text)
	if !s.game.Can(move) {
		panic("this move is not allowed now")
	}
	reserved -= s.game.Reserve()
	theirs -= s.game.Paid()
	s.game.Choose(move)
	price := int64(0)
	if rules.Costs(move) {
		price = s.game.Bet()
	}
	if s.game.WantsCards() {
		price += s.fee
		reserved += s.fee
		theirs += s.fee
		s.waits()
	} else {
		s.turns()
	}
	if price > 0 { // else the chain refuses coins that nobody looks at
		if _, amount := coinio.Receive(0, cur, Denom); amount != price {
			panic("attach exactly " + itoa(price) + Denom + ": the fee, and for a double or a split the first bet again")
		}
	}
	reserved += s.game.Reserve()
	theirs += s.game.Paid()
	s.note(move, text)
	s.save(i)
	deeds.Report(cross(cur), reserved)
}

// Leave ends the caller's seat and pays the bond back, or leaves it with the house if they never bet.
// Not with a hand in play. An ask can be taken back, with everything, once the house has let
// its time pass.
func Leave(cur realm, seat int64) {
	i, s := mustSeat(cur.Previous().Address(), seat)
	switch s.state {
	case Waits, Turn:
		panic("finish your hand first")
	case Asked:
		assertLate(s)
	}
	s.end(0, cur, i, "left")
}

// Timeout ends what a seat waits for, once its time is over. Anyone may call it. An ask goes
// back; a player who does not bet loses the seat; one who does not move stands, and the cards then follow
// from the texts given before, so that nobody can choose them by choosing when to call; and a player the
// house does not answer is paid as if their hands had won.
func Timeout(cur realm, player address, seat int64) {
	i, s := mustSeat(player, seat)
	if s.gone && s.state == Waits && runtime.ChainHeight() < s.due {
		return // somebody was faster: that must not spoil a transaction of the house
	}
	assertLate(s)
	s.timeout(0, cur, i)
}

func assertLate(s *seat) {
	if runtime.ChainHeight() < s.due {
		panic("this seat has time until height " + itoa(s.due))
	}
}

// timeout is Timeout for a seat whose time is over.
func (s *seat) timeout(_ int, rlm realm, i int) {
	assertCurrent(0, rlm)
	switch s.state {
	case Turn:
		reserved -= s.game.Reserve()
		for s.game.Turn() >= 0 {
			s.game.Choose(rules.Stand)
		}
		reserved += s.game.Reserve()
		// Two fees of the bond: this call, which the house's program sends if nobody else does, and the
		// last answer.
		s.bond -= 2 * s.fee
		reserved -= s.fee
		theirs -= s.fee
		s.gone = true
		s.waits()
		s.note("timeout", "")
		s.save(i)
		deeds.Report(cross(rlm), reserved)
		pay(0, rlm, s.house, s.fee)
	case Waits:
		due := s.settle(s.game.Concede(), "conceded") + s.fee + s.release()
		s.save(i)
		deeds.Report(cross(rlm), reserved)
		pay(0, rlm, s.player, due)
	default:
		s.end(0, rlm, i, "timeout")
	}
}

// --- the cards ---

// Accept seats a player who asks. end is the end of the chain of numbers that the house has made for
// this seat, OFF CHAIN. Only who opened the table can accept, only once, and only while the ask is
// younger than AskBlocks. The fee of the ask is paid to them.
func Accept(cur realm, player address, seat int64, end string) {
	if cur.Previous().Address() != house || !isOpen() {
		panic("only who opened the table, and while it is open")
	}
	i, s := mustSeat(player, seat)
	if s.state != Asked {
		panic("this seat is not asked for")
	}
	if runtime.ChainHeight() >= s.due {
		panic("the time to accept is over")
	}
	parse(end)
	theirs -= s.fee
	reserved -= s.fee
	s.number, s.house, s.shift = end, house, shift
	if !s.refill(Held()-s.fee, s.least, s.fee) {
		panic(noRoom)
	}
	s.save(i)
	deeds.Report(cross(cur), reserved)
	chain.Emit("Seated", "seat", itoa(s.id), "player", s.player.String(), "end", end, "limit", itoa(s.limit))
	pay(0, cur, s.house, s.fee)
}

// Reveal shows the house's next number for a hand that waits for cards, deals them, and
// pays the hand if they end it. Whoever knows the number may call it: only the right one
// is accepted, and the fee goes to whoever accepted the seat. The last number shown again, or one for a
// seat that is gone, changes nothing and is no error, so that nobody can spoil the house's
// transaction by copying a number from it.
func Reveal(cur realm, player address, seat int64, number string) {
	i := find(player)
	if i < 0 || slots[i].v == "" {
		return
	}
	s := load(i)
	if s.id != seat || s.state == Over || s.number == number {
		return
	}
	if s.state != Waits {
		panic("this seat waits for its player, not for the house")
	}
	n := parse(number)
	if sum := sha256.Sum256(n[:]); hex.EncodeToString(sum[:]) != s.number {
		panic("this is not the number the house sealed")
	}
	if runtime.ChainHeight() >= s.due { // it still counts, but the seat ends with this hand: nobody can come back to it much later
		s.gone = true
	}
	s.number = number
	s.shown++
	reserved -= s.game.Reserve()
	s.game.Draw(cards.NewRandom(n, Domain(s.id, s.hands-1, s.log)))
	reserved += s.game.Reserve()
	chain.Emit("Cards", "seat", itoa(s.id), "hand", itoa(s.hands-1), "number", number, "log", s.log, "game", s.game.String())
	earned, due := s.fee, int64(0)
	if s.game.Over() {
		due = s.settle(s.game.Payout(), "finished")
		if s.gone || s.shown+LongestHand > MaxNumbers || s.shift != shift || !isOpen() || s.bond < 2*fee || !s.refill(Held()-due-earned, minBet, fee) {
			due += s.release()
		} else {
			s.decks, s.soft17 = decks, hitSoft17
		}
	} else {
		reserved -= s.fee
		theirs -= s.fee
		s.turns()
	}
	s.save(i)
	deeds.Report(cross(cur), reserved)
	pay(0, cur, s.player, due)
	pay(0, cur, s.house, earned)
}

// Domain returns the text that separates one draw from every other. hand counts from 0.
func Domain(seat, hand int64, log string) string {
	return "cosmicbull/blackjack|" + path + "|" + itoa(seat) + "|" + itoa(hand) + "|" + log
}

func (s *seat) assertStep(step int64) {
	if s.step != step {
		panic("this is step " + itoa(s.step) + " of the seat, not " + itoa(step))
	}
	if runtime.ChainHeight() >= s.due {
		panic("the time for this is over")
	}
}

// waits and turns start the clock of the house and of the player.
func (s *seat) waits() { s.state, s.due = Waits, runtime.ChainHeight()+RevealBlocks }

func (s *seat) turns() { s.state, s.due = Turn, runtime.ChainHeight()+IdleBlocks }

// note counts a step and adds it with the player's text to the log. "bT,hT,sT" is a bet, a hit and a
// stand, each with its text T; "D" is a double, "p" a split and "t" a timeout, which has no text.
// Each entry of a finished hand has drawn cards, except a stand that is not the last entry: the
// other half of a split was still to play. The last entry of a conceded hand has drawn none.
func (s *seat) note(what, text string) {
	letter := what[:1]
	switch what {
	case rules.Double:
		letter = "D"
	case rules.Split:
		letter = "p"
	}
	if s.log != "" {
		s.log += ","
	}
	s.log += letter + text
	s.step++
	chain.Emit("Move", "seat", itoa(s.id), "hand", itoa(s.hands-1), "step", itoa(s.step), "move", what, "log", s.log, "bet", itoa(s.game.Bet()))
}

// settle records what a hand brought and takes it and its fee off the books. It returns the payout.
// The game is over, or conceded.
func (s *seat) settle(payout int64, how string) int64 {
	reserved -= s.game.Reserve() + s.fee
	theirs -= s.game.Paid() + s.fee
	s.how, s.payout, s.at = how, payout, runtime.ChainHeight()
	staked += s.game.Paid()
	paid += payout
	results++
	chain.Emit("HandClosed", "seat", itoa(s.id), "hand", itoa(s.hands-1), "player", s.player.String(), "how", how,
		"paid", itoa(s.game.Paid()), "payout", itoa(payout))
	return payout
}

// refill makes a seat ready for its next hand, with the smallest bet and the fee that hold for it, and
// sets its limit aside; held is what the table holds when all is paid. It reports false, and
// changes nothing, if the bankroll cannot cover the smallest bet.
func (s *seat) refill(held, least, fee int64) bool {
	limit := room(held, reserved)
	if limit < least*maxRisk {
		return false
	}
	now := runtime.ChainHeight()
	s.state, s.at, s.due, s.limit, s.least, s.fee = Ready, now, now+IdleBlocks, limit, least, fee
	reserved += limit
	return true
}

// release ends a seat and takes its bond off the books. It returns the bond, which is the player's.
func (s *seat) release() int64 {
	bond := s.bond
	reserved -= bond
	theirs -= bond
	s.bond, s.state = 0, Over
	return bond
}

// end closes a seat that is asked for or ready, and pays back what is the player's.
func (s *seat) end(_ int, rlm realm, i int, how string) {
	assertCurrent(0, rlm)
	due := int64(0)
	if s.state == Asked { // nobody accepted
		due = s.fee
		reserved -= s.fee
		theirs -= s.fee
	}
	never := s.state == Ready && s.step == 0
	reserved -= s.limit
	s.limit = 0
	due += s.release()
	if never { // the house keeps the bond
		due = 0
	}
	s.save(i)
	deeds.Report(cross(rlm), reserved)
	chain.Emit("Ended", "seat", itoa(s.id), "player", s.player.String(), "how", how, "back", itoa(due))
	pay(0, rlm, s.player, due)
}

// pay sends coins that are off the books already. Nothing is nothing.
func pay(_ int, rlm realm, to address, amount int64) {
	assertCurrent(0, rlm)
	if amount > 0 {
		coinio.Payout(0, rlm, to, Denom, amount)
	}
}

func assertCurrent(_ int, rlm realm) {
	if !rlm.IsCurrent() {
		panic("this needs the current realm")
	}
}

func assertText(s string) {
	if len(s) < MinTextLen || len(s) > MaxTextLen {
		panic("the text must be 16 to 64 random letters or digits")
	}
	for i := 0; i < len(s); i++ {
		if c := s[i]; !(c >= '0' && c <= '9' || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z') {
			panic("the text must be 16 to 64 random letters or digits")
		}
	}
}

// parse reads a number: 64 lowercase hex characters.
func parse(number string) (n [32]byte) {
	b, err := hex.DecodeString(number)
	if err != nil || len(b) != 32 || number != strings.ToLower(number) {
		panic("a number is 64 lowercase hex characters")
	}
	copy(n[:], b)
	return n
}

// --- storage ---

// clearable returns the places, but not that of own, whose seats an [Ask] ends because their time is over: at most
// [Clears], and those that hold coins of the house before asks that nobody accepted, which hold none.
func clearable(own int) (out []int) {
	for _, asks := range []bool{false, true} {
		for i := range slots {
			if i != own && slots[i].clears() && slots[i].is(Asked) == asks {
				if out = append(out, i); len(out) == Clears {
					return out
				}
			}
		}
	}
	return out
}

// place finds a slot for a player who asks: their last one, or any that is free.
func place(player address) int {
	free := -1
	for i := 0; i < Seats; i++ {
		taken, who := index[i*entryLen] == '+', index[i*entryLen+20:(i+1)*entryLen]
		if who == player.String() {
			if taken {
				panic("you have a seat already")
			}
			return i
		}
		if !taken && free < 0 {
			free = i
		}
	}
	if free < 0 {
		panic(full)
	}
	return free
}

// find returns the slot of a player's seat, taken or over, or -1.
func find(player address) int {
	for i := 0; i < Seats; i++ {
		if index[i*entryLen+20:(i+1)*entryLen] == player.String() {
			return i
		}
	}
	return -1
}

func mustSeat(player address, id int64) (int, *seat) {
	i := find(player)
	if i < 0 || index[i*entryLen] != '+' {
		panic("this player has no seat")
	}
	s := load(i)
	if s.id != id {
		panic("this player's seat is number " + itoa(s.id))
	}
	return i, s
}

func (s *seat) save(i int) {
	taken, game := "+", ""
	if s.state == Over {
		taken = "-"
	}
	if s.game != nil {
		game = s.game.String()
	}
	if entry := taken + pad(s.id) + s.player.String(); index[i*entryLen:(i+1)*entryLen] != entry {
		index = index[:i*entryLen] + entry + index[(i+1)*entryLen:]
	}
	slots[i].v = s.state[:1] + pad(s.due) + "|" + strings.Join([]string{
		s.player.String(), itoa(s.id), s.state, itoa(s.step), itoa(s.hands), itoa(s.shown), itoa(s.at), s.house.String(), itoa(s.shift), s.number,
		itoa(s.limit), itoa(s.least), itoa(s.fee), itoa(s.bond), strconv.Itoa(s.decks), strconv.FormatBool(s.soft17), strconv.FormatBool(s.gone),
		s.log, game, s.how, itoa(s.payout),
	}, "|")
}

// load reads what save wrote. No field can contain the separator.
func load(i int) *seat {
	f := strings.Split(slots[i].v, "|")
	s := &seat{
		due: slots[i].due(), player: address(f[1]), id: num(f[2]), state: f[3], step: num(f[4]), hands: num(f[5]), shown: num(f[6]), at: num(f[7]),
		house: address(f[8]), shift: num(f[9]), number: f[10], limit: num(f[11]), least: num(f[12]), fee: num(f[13]), bond: num(f[14]),
		decks: int(num(f[15])), soft17: f[16] == "true", gone: f[17] == "true", log: f[18], how: f[20], payout: num(f[21]),
	}
	if f[19] != "" {
		s.game = rules.Parse(f[19])
	}
	return s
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
