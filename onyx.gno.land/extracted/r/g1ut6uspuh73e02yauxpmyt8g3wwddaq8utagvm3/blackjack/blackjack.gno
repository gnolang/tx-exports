// Realm blackjack is a blackjack table where the house and the player make every card
// together, so that neither can choose it or know it beforehand. TEST TOKENS ONLY.
//
// # Where the cards come from
//
// No deck is ever shuffled, because then somebody would know its order. For every hand the
// house seals a chain of secret numbers beforehand, by publishing only its end:
//
//	n(63), n(62) = sha256(n(63)), ..., n(0) = sha256(n(1))        n(0) is the ticket
//
// A player takes a ticket with their bet, and then adds a random text of their own: first to
// cut the cards, and again with every move. Only then does the house show its next number,
// n(1), then n(2) and so on; the contract checks that it is the sealed one. The cards follow
// from both: the house had fixed its number before the player's text existed, and the player
// chose the text without knowing the number. Each remaining card of the shoe is equally
// likely.
//
// The cut is a step of its own because a text is public before it is recorded. A house that
// saw it together with the bet could compute the cards and refuse the bet. It cannot refuse
// a cut or a move: the bet is on the table, and nothing the house can do changes that.
//
//	value  = the house's number
//	domain = "cosmicbull/blackjack|" path "|" hand "|" log
//
// The log holds the hand's moves and texts so far, see [seat.note]. The packages cards
// and blackjack say how a card follows and what the rules are. Every finished hand keeps
// its log and the last number, from which all the earlier ones follow, so anyone can
// replay it.
//
// # A hand
//
//	Deal(ticket, decks, soft 17)    the bet is in
//	Act(hand, 0, "cut", text)       the player's first text
//	Reveal(player, hand, n)         the house's number: cards, and payment if they end the hand
//	Act(hand, step, move, text)     the player's move, answered by the next Reveal
//
// One number supplies every card up to the player's next decision, and the dealer's whole
// hand when none is left. A player holds one hand at a time.
//
// # Silence
//
// A house that dislikes a card could keep silent. After RevealBlocks anyone may call
// [Concede], and the player is paid as if every hand still in play had won, or as for a
// natural if there were no cards yet. No hidden card is worth more, so silence never pays.
// For the same reason a house must not take bets it cannot answer: it opens the table for a
// limited time and extends that while its program runs, and no hand is dealt while another
// that it sealed has waited longer than SlowBlocks. Moves are still accepted then, also a
// double or a split.
//
// A player who does not move for MoveBlocks stands, and one who does not cut within CutBlocks
// gets the bet back: see [Timeout]. No move is accepted after its deadline, so nobody can wait
// to see one and then choose between it and the timeout.
//
// # Money
//
// When a hand is dealt, the contract sets aside the bet and the most the house could
// ever lose on it, also after a split and two doubles. A later step never needs more
// than what is set aside plus what the player adds. The owner can withdraw only the
// rest. What is set aside is reported to deeds, so a marketplace can see it.
//
//	NetTreasury = Held - Reserved
//
// While the deed is consigned no hand is dealt and nothing is withdrawn; hands on the
// table finish and are paid. NetTreasury can rise during a sale but not fall. A sale voids
// the seller's tickets for good. Hands already on the table still need the numbers of
// whoever sealed them; without these they are conceded. Until they end they count towards
// the limits of the new owner, so buy a table when [InPlay] is 0.
//
// # Limits to know
//
// WHOEVER HAS THE HOUSE'S SECRET NUMBERS CAN WIN EVERY HAND, by trying texts until the
// cards suit them. That costs the bankroll, not the players. Keep the secret on one machine,
// and set a floor with [SetFloor]: no hand is dealt that could take the free treasury below
// it. If the secret may have leaked, stop the program
// from sealing more, then call [Discard]. Removing the operator
// hides their tickets only until the same address is appointed again.
//
// USE A RANDOM TEXT.
//
// # Storage
//
// The chain takes a deposit for what a transaction stores and gives it to whoever frees it.
// To keep that small, a player has one seat and every new hand is written over the last one:
// its deposit, up to about 0.25 GNOT, is paid once, and [Leave] frees it. Tickets and the
// lists of hands are short strings for the same reason. What remains: the deposit of a
// ticket and of the cards, together about 0.012 GNOT a hand, goes from the house to the
// player. Each of the first [KeepResults] results ever costs whoever ends that hand a deposit
// of about 0.25 GNOT, also in [Timeout] and [Concede].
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
	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/deeds/v2"
)

// Cut is the player's first step after the deal. The others are in the rules package.
const Cut = "cut"

const (
	// RevealBlocks is how long the house may take to show a number: about 12 minutes,
	// enough to restart its program.
	RevealBlocks = int64(200)

	// SlowBlocks is how long a hand of the present house may wait before no other is dealt.
	SlowBlocks = int64(20)

	// CutBlocks is how long a player may take to cut: about six minutes. Until then a hand
	// is free for its player, who gets the bet back, and must not block the table for long.
	CutBlocks = int64(100)

	// MoveBlocks is how long a player may take to move: about an hour.
	MoveBlocks = int64(1_000)

	// KeepResults is how many finished hands [Results] remembers.
	KeepResults = int64(20)

	// A player's text is 16 to 64 random letters or digits.
	MinTextLen = 16
	MaxTextLen = 64
)

// A seat holds a player's hand: the one in play, or the last one. It is stored as one
// short string, because its player pays for every byte.
type seat struct {
	player address
	id     int64  // the number of its ticket, which is never used again
	step   int64  // moves made so far; a move must name it
	due    int64  // height: Concede from here if cards are wanted, Timeout if not
	number string // the house's last number, first the ticket itself; hex
	log    string
	game   *rules.Game
	state  string // open, finished, conceded or returned
	payout int64  // once it is not open
}

var (
	path string  // this realm's own path, as registered in deeds
	self address // this realm's coin address

	seats  = avl.NewTree() // player -> encoded seat
	recent = avl.NewTree() // number mod KeepResults -> a finished hand, as JSON

	// cuts, waits and turns list the hands in play: those not cut yet, those that wait for the
	// house and those that wait for a move. Each hand is in exactly one of them, with its due
	// height in 19 digits and its player's address, and the longest wait comes first.
	cuts, waits, turns string

	decks     = 6
	hitSoft17 = false

	numHands int64 // ever dealt
	finished int64 // ever closed
)

func init(cur realm) {
	path = cur.PkgPath()
	self = cur.Address()
	owner := unsafe.OriginCaller()
	if owner == "" {
		// Only under `gno test`: on chain a deployment always has a creator.
		owner = chain.PackageAddress(path + "#unowned")
	}
	deeds.Register(cross(cur), owner)
}

// --- players ---

// Deal opens a hand for the attached coins, with one of the house's [Tickets]. wantDecks
// and wantHitSoft17 are the rules the player saw: the hand is refused if they have changed.
// The ticket's number becomes the hand's. The player cuts next, see [Act].
func Deal(cur realm, ticket int64, wantDecks int, wantHitSoft17 bool) int64 {
	player, bet := coinio.Receive(0, cur, Denom)
	assertOpen()
	if wantDecks != decks || wantHitSoft17 != hitSoft17 {
		panic("the rules have changed; look at them again")
	}
	if v := seats.Get(player.String()); v != nil && load(player.String(), v.(string)).state == "open" {
		panic("finish your hand first")
	}
	admit(bet)
	s := &seat{player: player, id: ticket, number: takeTicket(ticket), game: rules.New(bet, decks, hitSoft17), state: "open"}
	numHands++
	s.wait()
	s.put()
	deeds.Report(cross(cur), reserved)
	chain.Emit("HandDealt", "hand", itoa(s.id), "player", player.String(), "bet", itoa(bet))
	return ticket
}

// Act makes the caller's move: "cut" once after the deal, then "hit", "stand", "double" or
// "split". step is the number of moves the hand has had, the cut included, as [HandJSON] shows it, so that a late transaction can
// never land on a later decision. Attach a second bet of exactly the same size for a double
// or a split, and nothing for the others: the chain refuses a call with coins that the
// contract does not look at. text is new randomness of the player's own.
// Cut only when the deal is recorded.
func Act(cur realm, hand, step int64, move, text string) {
	s := mustSeat(cur.Previous().Address(), hand)
	if s.step != step {
		panic("this is step " + itoa(s.step) + " of the hand, not " + itoa(step))
	}
	if s.waitsForHouse() {
		panic("wait for the cards")
	}
	now, cutting := runtime.ChainHeight(), s.log == ""
	if now >= s.due {
		panic("the time for this move is over")
	}
	if cutting && now == s.due-CutBlocks {
		panic("cut in a later block than the deal: a text that is public before the bet is recorded lets the house refuse it")
	}
	assertText(text)
	if cutting != (move == Cut) || !cutting && !s.game.Can(move) {
		panic("this move is not allowed now")
	}
	if rules.Costs(move) {
		if _, amount := coinio.Receive(0, cur, Denom); amount != s.game.Bet() {
			panic("attach exactly the first bet again: " + itoa(s.game.Bet()) + Denom)
		}
	}
	s.lift()
	if !cutting {
		s.game.Choose(move)
	}
	s.step++
	s.note(move, text)
	s.put()
	deeds.Report(cross(cur), reserved)
}

// Leave gives up the caller's seat and returns its storage deposit. Not with a hand in play.
func Leave(cur realm) {
	player := cur.Previous().Address().String()
	v := seats.Get(player)
	if v == nil {
		panic("you have no seat")
	}
	if load(player, v.(string)).state == "open" {
		panic("finish your hand first")
	}
	seats.Remove(player)
}

// Timeout stands for a player who has not moved in time, or returns the bet of one who has
// not cut. Anyone may call it. The cards then follow from the texts the player gave
// before, so that nobody can choose them by choosing when to call.
func Timeout(cur realm, player address, hand int64) {
	s := mustSeat(player, hand)
	if s.waitsForHouse() {
		panic("this hand waits for the house, not for its player")
	}
	if runtime.ChainHeight() < s.due {
		panic("the player has until height " + itoa(s.due))
	}
	s.lift()
	if s.log == "" {
		s.close(0, cur, s.game.Paid(), "returned")
		return
	}
	for s.game.Turn() >= 0 {
		s.game.Choose(rules.Stand)
		s.step++
	}
	s.note("timeout", "")
	s.put()
	deeds.Report(cross(cur), reserved)
}

// Concede pays a player whose hand the house has not answered for RevealBlocks: see
// "Silence" above. Anyone may call it.
func Concede(cur realm, player address, hand int64) {
	s := mustSeat(player, hand)
	if !s.waitsForHouse() {
		panic("this hand waits for its player, not for the house")
	}
	if runtime.ChainHeight() < s.due {
		panic("the house has until height " + itoa(s.due))
	}
	s.lift()
	s.close(0, cur, s.game.Concede(), "conceded")
}

// --- the cards ---

// Reveal shows the house's next number for a hand that waits for cards, deals them, and
// pays the hand if they end it. Whoever knows the number may call it: only the right one
// is accepted. A number that has just been shown changes nothing and is no error, so that
// copying one of the house's numbers seldom spoils its transaction. It still does if the
// player has left or dealt again in between.
func Reveal(cur realm, player address, hand int64, number string) {
	if v := seats.Get(player.String()); v != nil {
		if s := load(player.String(), v.(string)); s.id == hand && s.number == number {
			return
		}
	}
	s := mustSeat(player, hand)
	if !s.waitsForHouse() {
		panic("this hand waits for its player, not for the house")
	}
	n := parse(number)
	if sum := sha256.Sum256(n[:]); hex.EncodeToString(sum[:]) != s.number {
		panic("this is not the number the house sealed")
	}
	s.lift()
	s.number = number
	s.game.Draw(cards.NewRandom(n, Domain(s.id, s.log)))
	s.wait()
	chain.Emit("Cards", "hand", itoa(s.id), "number", number, "log", s.log, "game", s.game.String())
	if s.game.Over() {
		s.close(0, cur, s.game.Payout(), "finished")
		return
	}
	s.put()
	deeds.Report(cross(cur), reserved)
}

// Domain returns the text that separates one draw from every other.
func Domain(hand int64, log string) string {
	return "cosmicbull/blackjack|" + path + "|" + itoa(hand) + "|" + log
}

// waitsForHouse reports whose turn it is: the house's once the player has cut or moved, the
// player's otherwise.
func (s *seat) waitsForHouse() bool { return s.log != "" && s.game.WantsCards() }

// note adds a move and the player's text to the log, and starts the clock of whoever is
// next. "cT,hT,sT" is a cut, a hit and a stand, each with its text T; "D" is a double, "p" a
// split and "t" a timeout, which has no text. Each entry of a finished hand has drawn cards,
// except a stand that is not the last entry: the other half of a split was still to play.
// The last entry of a conceded hand has drawn none.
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
	s.wait()
	chain.Emit("Move", "hand", itoa(s.id), "step", itoa(s.step), "move", what, "log", s.log)
}

func (s *seat) wait() {
	blocks := MoveBlocks
	switch s.list() {
	case &cuts:
		blocks = CutBlocks
	case &waits:
		blocks = RevealBlocks
	}
	s.due = runtime.ChainHeight() + blocks
}

// list returns the list a hand in play belongs to.
func (s *seat) list() *string {
	switch {
	case s.log == "":
		return &cuts
	case s.waitsForHouse():
		return &waits
	}
	return &turns
}

// close pays a hand that was lifted off the table and records it.
func (s *seat) close(_ int, rlm realm, payout int64, how string) {
	if !rlm.IsCurrent() {
		panic("close needs the current realm")
	}
	staked += s.game.Paid()
	paid += payout
	s.state, s.payout, s.due = how, payout, 0
	s.save()
	recent.Set(pad(finished%KeepResults), s.json())
	finished++
	deeds.Report(cross(rlm), reserved)
	chain.Emit("HandClosed", "hand", itoa(s.id), "player", s.player.String(), "how", how,
		"paid", itoa(s.game.Paid()), "payout", itoa(payout))
	if payout > 0 {
		coinio.Payout(0, rlm, s.player, Denom, payout)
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

// put sets a hand on the table and lift takes it off. Every step lifts a hand, changes it
// and puts it back, so the totals always equal the sum over the table.
func (s *seat) put() {
	reserved += s.game.Reserve()
	inPlay += s.game.Paid()
	s.save()
	// Due heights in one list never go down, so its first hand has waited longest.
	*s.list() += s.entry()
}

func (s *seat) lift() {
	reserved -= s.game.Reserve()
	inPlay -= s.game.Paid()
	l := s.list()
	*l = without(*l, s.entry())
}

func (s *seat) entry() string { return pad(s.due) + s.player.String() }

// entryLen is the length of an entry: 19 digits and an address.
const entryLen = 19 + 40

func without(list, entry string) string {
	for i := 0; i < len(list); i += entryLen {
		if list[i:i+entryLen] == entry {
			return list[:i] + list[i+entryLen:]
		}
	}
	panic("this hand is not in its list")
}

func (s *seat) save() {
	seats.Set(s.player.String(), strings.Join([]string{itoa(s.id), itoa(s.step), itoa(s.due), s.number, s.log, s.game.String(), s.state, itoa(s.payout)}, "|"))
}

// load reads what save wrote. No field can contain the separator.
func load(player, v string) *seat {
	f := strings.Split(v, "|")
	return &seat{player: address(player), id: num(f[0]), step: num(f[1]), due: num(f[2]), number: f[3], log: f[4], game: rules.Parse(f[5]), state: f[6], payout: num(f[7])}
}

func mustSeat(player address, hand int64) *seat {
	v := seats.Get(player.String())
	if v == nil {
		panic("this player has no hand on the table")
	}
	s := load(player.String(), v.(string))
	if s.state != "open" {
		panic("this player has no hand on the table")
	}
	if s.id != hand {
		panic("this player's hand is number " + itoa(s.id))
	}
	return s
}

// pad makes numbers sort in order as tree keys.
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
