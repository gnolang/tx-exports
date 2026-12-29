// Realm blackjack is a blackjack table that runs by itself. A player bets and moves, public random numbers deal the cards,
// and the contract pays. Nobody runs a program for it, and nobody has a secret. It can be sold as a whole. TEST TOKENS ONLY.
//
// This is the fourth version. In the third, a program of the house had to answer every move, and its owner knew
// the numbers. Here the owner owns a bankroll and nothing else. The price is time: every move that needs a card waits for the next number,
// about a minute.
//
// # A hand
//
//	Deal                       the bet is attached; then a draw brings two cards and the dealer's first
//	Act(hit, stand, ...)       the player's move; then a draw brings the cards it needs
//	Act, ...                   until the player stands, is over 21, or has 21
//
// The last draw brings the dealer's cards as well. The rules are those of the package blackjack: 4, 6 or 8 decks, fresh for each hand, a natural pays 3 to 2,
// one split, doubling any two cards.
//
// # Where the cards come from
//
// Independent organisations together publish a random number every three seconds, with a signature that proves it: the
// network "evmnet" of drand. [Deal] and every move that needs cards write down which of these draws will decide: the first one that is
// published more than [Wait] seconds after the clock of the chain. So nobody can know the cards when the move is recorded, and nobody can
// change which draw counts. Once it is published,
//
//	value = sha256(signature of the draw)
//	cards = drawn without bias from what is left of the decks, from value and
//	        "cosmicbull/blackjack|" path "|" number of the hand "|" number of its draw, from 0
//
// See the package cards for the last step.
//
// # Settling
//
// [Settle] takes the signature, which anybody can read from drand, checks it, and deals to every hand that waits
// for that draw. Anybody may call it. The coins always go to the player. [Deal] and [Act] can bring a signature as well, and settle with it
// first. So a player sees their cards as soon as the number is public, and shows it to the contract together with their next move.
//
// # When a player does not move
//
// [TurnTime] after the cards were dealt on the chain anybody may call [Timeout]: every hand stands as it is, and the next draw brings the dealer's cards. [Deal] does it
// for up to three others. The clock runs on while the chain stands still.
//
// A hand keeps its place, and what is set aside for it, until its last draw. So when there is no place or not enough bankroll for a bet, [Deal] still settles and ends turns
// as far as it can, gives the bet back, and returns -1: the table becomes free by itself, also if all its players have left.
//
// # Money
//
//	NetTreasury = Held - Reserved
//
// Reserved is the most that the hands on the table can still bring, also if every one of them is split and doubled. So no double and no split is ever refused for
// want of a bankroll. The owner can withdraw only the rest. It is reported to deeds, so a marketplace can see it.
//
// # A sale
//
// Ownership lives in r/deeds. While the deed is consigned to a marketplace the game goes on as usual, and nothing can be
// withdrawn and no term changed. NetTreasury moves with the game, so a buyer should name the least they accept: the marketplace nile/v2
// refuses the purchase below it. The seller knows nothing that others do not. When the deed passes on the game goes on, for the new owner, with the terms and
// the floor that it had, and closed if it was closed.
//
// # Limits to know
//
// THE GAME TRUSTS DRAND. If enough of its organisations worked together they could know the numbers early and win. If
// it stopped for good, hands of the last hour could not be finished, and after 30 days they would be lost: see [Expire]. Later ones are refused,
// because a hand and a move need a number not older than an hour.
//
// IT TRUSTS THE CLOCK OF THE CHAIN to be less than [Wait] seconds late. The clock of a block is that of the block before it. So in the first block
// after the whole chain has stood still, as it does for an upgrade, whoever gets a bet or a move in may know the cards. No contract can notice that
// at once. So each such block takes on no more than 1/25 of the bankroll in new hands, and settles nothing that it has recorded itself. Moves on hands that are already on
// the table can be made with known cards as well, and cost up to what was set aside for them before: with all hands together at most a quarter
// of the bankroll. The owner can call [Close] well before an upgrade that has been announced, wait until [Waiting] is 0, ending late turns
// with [Timeouts] and bringing the numbers with [Settle], and call [Open] after it.
//
// SETTLE A WIN WITHIN 30 DAYS. Afterwards anybody can end it for the house.
package blackjack

import (
	"chain"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	rules "gno.land/p/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/blackjack"
	"gno.land/p/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/cards"
	"gno.land/p/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/coinio"
	"gno.land/r/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/deeds/v2"
)

const (
	// TurnTime is how long nobody else can end a player's turn, in seconds.
	TurnTime = int64(300)

	// Clears is how many turns whose time is over a [Deal] ends for others.
	Clears = 3

	isTurn = "t" // in the index: the player must move
)

type hand struct {
	id     int64
	player address
	turn   bool   // the player must move; else it waits for a draw, or is over
	until  int64  // the draw it waits for, or when the turn's time is over
	steps  int64  // moves made, the bet included: a move must name it
	draws  int64  // draws dealt
	log    string // b, h, s, d, p or t for each move, with the draw it waited for, or none
	game   *rules.Game
	payout int64
	how    string // "" while it is on the table, then "finished" or "expired"
}

func init(cur realm) {
	path = cur.PkgPath()
	self = cur.Address()
	initPlaces()
	owner := unsafe.OriginCaller()
	if owner == "" {
		// Only under `gno test`: on chain a deployment always has a creator.
		owner = chain.PackageAddress(path + "#unowned")
	}
	deeds.Register(cross(cur), owner)
}

// Deal bets the attached coins on a new hand and returns its number; or -1, with the bet given back, if every place is taken or the
// bankroll cannot cover it now: see maxBet in [JSON]. wantDecks and wantHitSoft17 are the rules that the player saw:
// if they have changed, the bet is refused.
//
// round and signature are a public random number: 0 and "" for none. If there are hands that wait for it, they are dealt to first. One
// is needed if the contract has seen none of the last hour. The hand's own number is published about [Wait] seconds later.
func Deal(cur realm, wantDecks int, wantHitSoft17 bool, round int64, signature string) int64 {
	player, bet := coinio.Receive(0, cur, Denom)
	if signature != "" || round != 0 {
		resolve(0, cur, round, prove(round, signature))
	}
	assertFresh()
	for i, n := 0, 0; i < Places && n < Clears; i++ {
		if stateAt(i) == isTurn && now() >= forAt(i) {
			load(i).stand(i)
			n++
		}
	}
	if !open {
		panic(shut)
	}
	if wantDecks != decks || wantHitSoft17 != hitSoft17 {
		panic("the rules have changed; look at them again")
	}
	if bet < minBet || bet%2 != 0 {
		panic("a bet is an even number of " + Denom + ", at least " + itoa(minBet))
	}
	place := free()
	if place < 0 || bet > room(Held()-bet)/maxRisk { // what was settled and ended above stays so
		deeds.Report(cross(cur), reserved)
		chain.Emit("NoRoom", "player", player.String(), "back", itoa(bet))
		coinio.Payout(0, cur, player, Denom, bet)
		return -1
	}
	take(maxRisk*bet, Held()-bet)
	h := &hand{id: nextID, player: player, game: rules.New(bet, decks, hitSoft17)}
	nextID++
	h.book(1)
	h.waits("b")
	h.save(place)
	deeds.Report(cross(cur), reserved)
	chain.Emit("Dealt", "hand", itoa(h.id), "player", player.String(), "bet", itoa(bet), "round", itoa(h.until))
	return h.id
}

// Act makes the player's move: "hit", "stand", "double" or "split". step is the number of moves made so far, the bet included, as [HandsJSON]
// shows it, so that a late transaction can never play twice. Attach the first bet again to double or split, and nothing otherwise.
//
// round and signature are the public random number that the hand has waited for, if the contract has not seen it yet; else 0 and "".
func Act(cur realm, id, step int64, move string, round int64, signature string) {
	if signature != "" || round != 0 {
		resolve(0, cur, round, prove(round, signature))
	}
	assertFresh()
	i := find(id)
	h := load(i)
	if h.player != cur.Previous().Address() {
		panic("this is the hand of somebody else")
	}
	if !h.turn {
		panic("this hand waits for draw " + itoa(h.until))
	}
	if h.steps != step {
		panic("this is move " + itoa(h.steps) + " of the hand, not " + itoa(step))
	}
	if !h.game.Can(move) {
		panic("this move is not allowed now")
	}
	if rules.Costs(move) { // else the chain refuses coins that nobody looks at
		if _, amount := coinio.Receive(0, cur, Denom); amount != h.game.Bet() {
			panic("attach the first bet again: " + itoa(h.game.Bet()) + Denom)
		}
	}
	h.book(-1)
	h.game.Choose(move)
	h.book(1)
	letter := move[:1]
	if move == rules.Split {
		letter = "p"
	}
	if h.game.WantsCards() {
		h.waits(letter)
	} else {
		h.turns(letter)
	}
	h.save(i)
	deeds.Report(cross(cur), reserved)
	chain.Emit("Moved", "hand", itoa(id), "step", itoa(step), "move", move, "round", itoa(h.waitsFor()))
}

// Settle deals to every hand that waits for a draw, and returns how many those were. Anybody may call it. If somebody else was faster it
// changes nothing, and is no error.
func Settle(cur realm, round int64, signature string) int {
	return resolve(0, cur, round, prove(round, signature))
}

// resolve deals to the hands that wait for a draw whose value is known, and pays those that end.
func resolve(_ int, rlm realm, round int64, value [32]byte) int {
	assertCurrent(0, rlm)
	due := waitingFor(round)
	won := []*hand{}
	for _, i := range due {
		h := load(i)
		h.book(-1)
		h.game.Draw(cards.NewRandom(value, Domain(h.id, h.draws)))
		h.draws++
		h.book(1)
		chain.Emit("Cards", "hand", itoa(h.id), "round", itoa(round), "game", h.game.String())
		if !h.game.Over() {
			h.turns("")
			h.save(i)
			continue
		}
		if h.finish(i, h.game.Payout(), "finished"); h.payout > 0 {
			won = append(won, h)
		}
	}
	if len(due) > 0 {
		deeds.Report(cross(rlm), reserved)
	}
	for _, h := range won {
		coinio.Payout(0, rlm, h.player, Denom, h.payout)
	}
	return len(due)
}

// Domain returns the text that separates one draw of cards from every other. draw counts the draws of a hand from 0.
func Domain(id, draw int64) string {
	return "cosmicbull/blackjack|" + path + "|" + itoa(id) + "|" + itoa(draw)
}

// Timeouts stands for every player whose turn has lasted longer than [TurnTime], and returns how many those were. Anybody may call it.
func Timeouts(cur realm) (n int) {
	assertFresh()
	for i := 0; i < Places; i++ {
		if stateAt(i) == isTurn && now() >= forAt(i) {
			load(i).stand(i)
			n++
		}
	}
	deeds.Report(cross(cur), reserved)
	return n
}

// Timeout does it for one.
func Timeout(cur realm, id int64) {
	assertFresh()
	i := find(id)
	h := load(i)
	if !h.turn || now() < h.until {
		panic("this hand is not out of time")
	}
	h.stand(i)
	deeds.Report(cross(cur), reserved)
}

func (h *hand) stand(i int) {
	h.book(-1)
	for h.game.Turn() >= 0 {
		h.game.Choose(rules.Stand)
	}
	h.book(1)
	h.waits("t")
	h.save(i)
	chain.Emit("TimedOut", "hand", itoa(h.id), "round", itoa(h.until))
}

// Expire ends a hand that nobody has settled within 30 days of its draw, or of the end of its turn, for the house. Its player could have done it, and so could
// anybody else. Without an end, the coins of a hand whose number never comes would be locked forever. Anybody may call it.
func Expire(cur realm, id int64) {
	i := find(id)
	h := load(i)
	from := h.until
	if !h.turn {
		from = timeOf(h.until)
	}
	if now() < from+Expiry {
		panic("this hand can still be played")
	}
	h.finish(i, 0, "expired")
	deeds.Report(cross(cur), reserved)
}

// book puts a hand on the books, with 1, or takes it off, with -1.
func (h *hand) book(sign int64) {
	reserved += sign * h.game.Reserve()
	theirs += sign * h.game.Paid()
}

// waits makes a hand wait for the next draw that nobody can know, after a move.
func (h *hand) waits(letter string) {
	h.turn, h.until = false, nextRound()
	h.note(letter + itoa(h.until))
}

// turns gives the player the next move, after a move that needed no cards or, with "", after cards.
func (h *hand) turns(letter string) {
	h.turn, h.until = true, now()+TurnTime
	if letter != "" {
		h.note(letter)
	}
}

func (h *hand) note(entry string) {
	if h.log != "" {
		h.log += ","
	}
	h.log += entry
	h.steps++
}

func (h *hand) waitsFor() int64 {
	if h.turn || h.how != "" {
		return 0
	}
	return h.until
}

// finish takes a hand off the table and the books.
func (h *hand) finish(i int, payout int64, how string) {
	h.book(-1)
	h.payout, h.how = payout, how
	staked += h.game.Paid()
	paid += payout
	results++
	h.turn, h.until = false, results
	h.save(i)
	chain.Emit("HandClosed", "hand", itoa(h.id), "player", h.player.String(), "how", how, "paid", itoa(h.game.Paid()), "payout", itoa(payout))
}

// least is the room that the smallest bet needs.
func least() int64 { return minBet * maxRisk }

func (h *hand) save(i int) {
	state := isWaits
	if h.how != "" {
		state = isOver
	} else if h.turn {
		state = isTurn
	}
	write(i, state, h.until, h.id, strings.Join([]string{
		h.player.String(), itoa(h.steps), itoa(h.draws), h.log, h.game.String(), itoa(h.payout), h.how,
	}, "|"))
}

func load(i int) *hand {
	f := strings.Split(places[i].v, "|")
	return &hand{id: idAt(i), until: forAt(i), turn: stateAt(i) == isTurn, player: address(f[0]), steps: num(f[1]), draws: num(f[2]), log: f[3],
		game: rules.Parse(f[4]), payout: num(f[5]), how: f[6]}
}

// JSON returns the table's state as a JSON object, for clients. closed says why a bet would be refused now; maxBet is the highest bet that is possible,
// and room what one more hand may cost the house. proven is when the newest number that the contract has seen was published, and time is the chain's clock.
func JSON() string {
	return "{" + common() + `,"maxBet":` + itoa(positive(room(Held()))/maxRisk/2*2) + `,"decks":` + strconv.Itoa(decks) +
		`,"hitSoft17":` + strconv.FormatBool(hitSoft17) + `,"turnTime":` + itoa(TurnTime) + "}"
}

// HandsJSON returns the hands on the table and the latest that are over, as a JSON list. A hand that is not over waits for the draw
// round, or, if round is 0, for its player, whom nobody hurries before until. log has the moves: a letter (b bet, h hit, s stand, d double, p split, t time is over) and
// the draw that dealt to it, if it needed cards.
func HandsJSON() string {
	out := []string{}
	for i, p := range places {
		if p.v == "" {
			continue
		}
		h := load(i)
		until, round := int64(0), h.waitsFor()
		if h.turn {
			until = h.until
		}
		out = append(out, `{"id":`+itoa(h.id)+`,"player":"`+h.player.String()+`","round":`+itoa(round)+`,"until":`+itoa(until)+
			`,"step":`+itoa(h.steps)+`,"log":"`+h.log+`","game":"`+h.game.String()+`","paid":`+itoa(h.game.Paid())+`,"payout":`+itoa(h.payout)+`,"how":"`+h.how+`"}`)
	}
	return "[" + strings.Join(out, ",") + "]"
}

// Render shows the table's state. It takes no input from the path.
func Render(_ string) string {
	soft := "stands on every 17"
	if hitSoft17 {
		soft = "takes a card on a soft 17"
	}
	return "# blackjack\n\n**Test tokens only.** " + commonText() + "- rules: " + strconv.Itoa(decks) + " decks, the dealer " + soft + ", a natural pays 3 to 2\n"
}
