// Package blackjack is the rules of one hand of blackjack: which moves are legal,
// what the dealer does, what is paid, and the most the house can still lose. It
// holds no coins, reads no chain state and has no source of randomness.
//
// # The rules
//
// A fresh shoe for every hand. A natural (an ace and a ten-valued card as the first
// two) pays 3 to 2. A player may double any two cards, also after a split, and gets
// exactly one more. Two cards of the same rank may be split once; split aces get
// one card each and no more. 21 after a split is not a natural. A hand of 21 stands
// by itself. There is no insurance and no surrender.
//
// The dealer's second card is drawn only when the player has finished, so there is
// no hidden card for anyone to know. A dealer's natural takes only the ORIGINAL bet:
// what was added by doubling or splitting is returned, also on a hand that went
// over 21. That gives the player the same result as a table where the dealer looks
// for a natural first.
//
// # How a hand runs
//
//	g := New(bet, decks, hitSoft17)   // cards wanted
//	g.Draw(random)                    // the player's turn, or over
//	g.Choose(Hit)                     // cards wanted again
//	g.Draw(random)                    // and so on, until g.Over()
//
// [Game.Draw] deals everything up to the player's next real decision, and the
// dealer's whole hand when none is left. The caller must record the choice before
// the random value of the next Draw can be known.
//
// # Money
//
// [Game.Reserve] is what must be set aside: everything the player has paid in, and
// the most the house can still lose. It never grows by more than the coins the
// player adds, so a house that can cover a hand when it is dealt can always finish
// it. [Game.Payout] never exceeds it, and neither does [Game.Concede], what a house owes
// that will not deal the next cards.
package blackjack

import (
	"strconv"
	"strings"

	"gno.land/p/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/cards"
)

// The moves of a player.
const (
	Hit    = "hit"
	Stand  = "stand"
	Double = "double"
	Split  = "split"
)

const ace = 0

// What a game is waiting for.
const (
	wantDeal   = 'd' // the first three cards
	wantHit    = 'h' // one card for the hand in turn
	wantSplit  = 'p' // one card for each half of a pair
	wantDealer = 's' // the dealer's cards
	turn       = 't' // a move of the player
	over       = 'o'
)

type hand struct {
	cards   []int
	doubled bool
	done    bool // no more moves: stood, doubled, 21 or more, or split aces
}

// Game is one hand of blackjack against the dealer: one or, after a split, two
// hands of the player.
type Game struct {
	bet       int64
	decks     int
	hitSoft17 bool
	phase     byte
	dealer    []int
	hands     []hand
}

// New starts a game for bet, which must be positive and even so that 3 to 2 is
// exact. Fewer than 4 decks are refused: with one deck these rules favour the player.
func New(bet int64, decks int, hitSoft17 bool) *Game {
	if bet < 2 || bet%2 != 0 || bet > MaxBet {
		panic("blackjack: the bet must be even and positive")
	}
	AssertDecks(decks)
	return &Game{bet: bet, decks: decks, hitSoft17: hitSoft17, phase: wantDeal, hands: []hand{{}}}
}

// MaxBet keeps every sum far from overflowing.
const MaxBet = int64(1_000_000_000_000_000)

// AssertDecks panics unless a game may use this number of decks.
func AssertDecks(decks int) {
	if decks != 4 && decks != 6 && decks != 8 {
		panic("blackjack: decks must be 4, 6 or 8")
	}
}

// Total returns the best value of a hand, and whether an ace in it counts 11.
func Total(hand []int) (total int, soft bool) {
	aces := false
	for _, c := range hand {
		r := cards.Rank(c)
		if r == ace {
			aces = true
		}
		if r > 9 {
			r = 9
		}
		total += r + 1
	}
	if aces && total <= 11 {
		return total + 10, true
	}
	return total, false
}

// Natural reports whether two cards make 21.
func Natural(hand []int) bool {
	t, _ := Total(hand)
	return len(hand) == 2 && t == 21
}

// --- playing ---

// WantsCards reports whether the game waits for [Game.Draw].
func (g *Game) WantsCards() bool { return g.phase != turn && g.phase != over }

// Over reports whether the game is finished and can be paid.
func (g *Game) Over() bool { return g.phase == over }

// Turn returns which hand the player must move for, or -1.
func (g *Game) Turn() int {
	if g.phase != turn {
		return -1
	}
	return g.current()
}

// Can reports whether move is legal now.
func (g *Game) Can(move string) bool {
	if g.phase != turn {
		return false
	}
	h := g.hands[g.current()]
	switch move {
	case Hit, Stand:
		return true
	case Double:
		return len(h.cards) == 2
	case Split:
		return g.pair()
	}
	return false
}

// Costs reports whether move takes a second bet of the same size.
func Costs(move string) bool { return move == Double || move == Split }

// Choose records the player's move. A legal double or split must already be paid.
// Afterwards the game wants cards, unless the player stood on the first of two hands.
func (g *Game) Choose(move string) {
	if !g.Can(move) {
		panic("blackjack: this move is not allowed now")
	}
	h := &g.hands[g.current()]
	switch move {
	case Hit:
		g.phase = wantHit
	case Double:
		h.doubled = true
		g.phase = wantHit
	case Split:
		a, b := h.cards[0], h.cards[1]
		g.hands = []hand{{cards: []int{a}}, {cards: []int{b}}}
		g.phase = wantSplit
	case Stand:
		h.done = true
		if g.current() < 0 {
			g.phase = wantDealer
		}
	}
}

// Draw deals the cards the game waits for, up to the next decision or the end.
func (g *Game) Draw(r *cards.Random) {
	if !g.WantsCards() {
		panic("blackjack: no cards are wanted")
	}
	s := cards.NewShoe(g.decks, g.dealt())
	g.draw(func() int { return s.Draw(r) })
}

func (g *Game) draw(next func() int) {
	switch g.phase {
	case wantDeal:
		g.give(0, next())
		g.dealer = append(g.dealer, next())
		g.give(0, next())
	case wantHit:
		g.give(g.current(), next())
	case wantSplit:
		g.give(0, next())
		g.give(1, next())
	}
	if g.current() >= 0 {
		g.phase = turn
		return
	}
	g.finish(next)
	g.phase = over
}

// give deals one card to a hand and closes it when it can take no other.
func (g *Game) give(i, card int) {
	h := &g.hands[i]
	h.cards = append(h.cards, card)
	if t, _ := Total(h.cards); t >= 21 || h.doubled || g.phase == wantSplit && cards.Rank(h.cards[0]) == ace {
		h.done = true
	}
}

// finish plays the dealer's hand, as far as it matters.
func (g *Game) finish(next func() int) {
	live := false // some hand is compared with the dealer's total
	for _, h := range g.hands {
		if t, _ := Total(h.cards); t <= 21 && !g.natural() {
			live = true
		}
	}
	up := cards.Rank(g.dealer[0])
	// The second card matters by itself when a natural would push the player's or
	// return what was added to the bet.
	if live || (up == ace || up >= 9) && (g.natural() || g.Paid() > g.bet) {
		g.dealer = append(g.dealer, next())
	}
	for live {
		t, soft := Total(g.dealer)
		if t > 17 || t == 17 && !(soft && g.hitSoft17) {
			return
		}
		g.dealer = append(g.dealer, next())
	}
}

// --- money ---

// Paid returns what the player has put in: the bet, and as much again for a split
// and for each double.
func (g *Game) Paid() int64 {
	sum := int64(0)
	for _, h := range g.hands {
		sum += g.stake(h)
	}
	return sum
}

// Risk returns the most the house can still lose, beyond giving back Paid.
func (g *Game) Risk() int64 {
	switch {
	case g.phase == over:
		if win := g.Payout() - g.Paid(); win > 0 {
			return win
		}
		return 0
	case g.phase == wantDeal, g.phase == turn && g.pair() && cards.Rank(g.hands[0].cards[0]) != ace:
		return 4 * g.bet // a split with both halves doubled
	case g.phase == wantSplit && cards.Rank(g.hands[0].cards[0]) != ace:
		return 4 * g.bet
	}
	drawing := -1 // the hand that asked for a card can no longer double
	if g.phase == wantHit {
		drawing = g.current()
	}
	sum := int64(0)
	for i, h := range g.hands {
		if t, _ := Total(h.cards); t > 21 {
			continue
		}
		if !h.done && len(h.cards) == 2 && i != drawing {
			sum += 2 * g.bet
			continue
		}
		sum += g.stake(h)
	}
	return sum
}

// Reserve returns what must be set aside for this game.
func (g *Game) Reserve() int64 {
	if g.phase == over {
		return g.Payout()
	}
	return g.Paid() + g.Risk()
}

// Payout returns what the player gets back, bets included, once the game is over.
func (g *Game) Payout() int64 {
	if g.phase != over {
		panic("blackjack: the game is not over")
	}
	if Natural(g.dealer) {
		if g.natural() {
			return g.bet
		}
		return g.Paid() - g.bet
	}
	if g.natural() {
		return g.bet / 2 * 5
	}
	d, _ := Total(g.dealer)
	sum := int64(0)
	for _, h := range g.hands {
		t, _ := Total(h.cards)
		switch {
		case t > 21:
		case d > 21 || t > d:
			sum += 2 * g.stake(h)
		case t == d:
			sum += g.stake(h)
		}
	}
	return sum
}

// Concede returns what the player gets if the house will not deal the cards the game
// waits for: every hand that is not over 21 counts as won, and a bet without any cards
// as a natural. No card the house could be hiding is worth more to the player, so
// a house never gains by keeping silent.
func (g *Game) Concede() int64 {
	if !g.WantsCards() {
		panic("blackjack: no cards are wanted")
	}
	if g.phase == wantDeal {
		return g.bet / 2 * 5
	}
	sum := int64(0)
	for _, h := range g.hands {
		if t, _ := Total(h.cards); t <= 21 {
			sum += 2 * g.stake(h)
		}
	}
	return sum
}

// --- views ---

func (g *Game) Bet() int64      { return g.bet }
func (g *Game) Decks() int      { return g.decks }
func (g *Game) HitSoft17() bool { return g.hitSoft17 }
func (g *Game) Dealer() []int   { return append([]int{}, g.dealer...) }
func (g *Game) Hands() int      { return len(g.hands) }

// Hand returns a copy of the player's i-th hand.
func (g *Game) Hand(i int) (cards []int, doubled, done bool) {
	h := g.hands[i]
	return append([]int{}, h.cards...), h.doubled, h.done
}

// letters encodes a card as one character.
const letters = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"

// String returns the game as one short line that [Parse] reads back:
//
//	bet/decks/17/phase/dealer/hand[/hand]
//
// 17 is H if the dealer hits a soft 17 and S if not. A card is one letter, A..Z and
// then a..z for cards 0..51. A hand ends with 2 if it was doubled and . if it is done.
func (g *Game) String() string {
	s17 := "S"
	if g.hitSoft17 {
		s17 = "H"
	}
	out := strconv.FormatInt(g.bet, 10) + "/" + strconv.Itoa(g.decks) + "/" + s17 + "/" + string(rune(g.phase)) + "/" + write(g.dealer)
	for _, h := range g.hands {
		out += "/" + write(h.cards)
		if h.doubled {
			out += "2"
		}
		if h.done {
			out += "."
		}
	}
	return out
}

// Parse reads what [Game.String] wrote. It is meant for a contract reading its own
// storage and does not check that the game could have happened.
func Parse(s string) *Game {
	f := strings.Split(s, "/")
	if len(f) != 6 && len(f) != 7 || len(f[3]) != 1 {
		panic("blackjack: not a game")
	}
	bet, err := strconv.ParseInt(f[0], 10, 64)
	if err != nil {
		panic(err)
	}
	decks, err := strconv.Atoi(f[1])
	if err != nil {
		panic(err)
	}
	g := New(bet, decks, f[2] == "H")
	g.phase, g.dealer, g.hands = f[3][0], read(f[4]), nil
	for _, x := range f[5:] {
		h := hand{done: strings.HasSuffix(x, ".")}
		x = strings.TrimSuffix(x, ".")
		h.doubled = strings.HasSuffix(x, "2")
		h.cards = read(strings.TrimSuffix(x, "2"))
		g.hands = append(g.hands, h)
	}
	return g
}

func write(hand []int) string {
	b := make([]byte, len(hand))
	for i, c := range hand {
		b[i] = letters[c]
	}
	return string(b)
}

func read(s string) []int {
	var out []int
	for i := 0; i < len(s); i++ {
		c := strings.IndexByte(letters, s[i])
		if c < 0 {
			panic("blackjack: not a card")
		}
		out = append(out, c)
	}
	return out
}

// --- internals ---

// current returns the first hand that can still move, or -1.
func (g *Game) current() int {
	for i, h := range g.hands {
		if !h.done {
			return i
		}
	}
	return -1
}

// pair reports whether the player holds one unsplit pair.
func (g *Game) pair() bool {
	c := g.hands[0].cards
	return len(g.hands) == 1 && len(c) == 2 && cards.Rank(c[0]) == cards.Rank(c[1])
}

func (g *Game) natural() bool { return len(g.hands) == 1 && Natural(g.hands[0].cards) }

func (g *Game) stake(h hand) int64 {
	if h.doubled {
		return 2 * g.bet
	}
	return g.bet
}

func (g *Game) dealt() []int {
	out := append([]int{}, g.dealer...)
	for _, h := range g.hands {
		out = append(out, h.cards...)
	}
	return out
}
