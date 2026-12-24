// Realm roulette is a European roulette table where every player has a wheel of their own
// and makes each number together with the house, so that neither can choose it or know it
// beforehand. TEST TOKENS ONLY.
//
// # Where a number comes from
//
// For every seat the house seals a chain of secret numbers beforehand, by publishing only
// its end:
//
//	n(63), n(62) = sha256(n(63)), ..., n(0) = sha256(n(1))        n(0) is the ticket
//
// A player sits down with a ticket. Each spin brings the chips and a random text of the
// player's own. Only then does the house show its next number; the contract checks that it
// is the sealed one, and the pocket follows from both:
//
//	value  = the house's number
//	domain = "cosmicbull/roulette|" path "|" seat "|" step "|" bets "|" text
//	pocket = the first unbiased number below 37, see the package cards
//
// The house had fixed its number before the text existed, and the player chose the text
// without knowing the number.
//
// # Why one transaction is enough for a spin
//
// A text is public before it is recorded. Whoever holds the house's numbers can compute the
// pocket at once, and a house that could still refuse the spin would refuse the good ones. So
// it cannot: when a player sits down, and again with every result, the contract sets aside
// the most the NEXT spin may cost, its limit. [Spin] looks at nothing but the player's own
// seat. Closing or selling the table, new rules, discarded tickets and other players do not
// touch it.
//
// # A seat
//
//	Sit(ticket, smallest spin)        a seat and a limit; the bond is attached
//	Spin(seat, step, bets, text)      the chips are attached
//	Reveal(player, seat, n)           the house's number: the pocket, and payment
//	Spin, Reveal, ...                 until the player leaves or stops
//
// After a result the seat gets a new limit, from the bankroll as it is then. It ends instead
// when the table is closed or for sale, when its ticket was sealed by an earlier house or
// before a [Discard], or when the chain has no numbers left.
//
// # Silence
//
// A house that dislikes a pocket could keep silent. After RevealBlocks anyone may call
// [Concede], and the player gets the best result of all 37 numbers. No hidden pocket is worth
// more, so silence never pays. The seat is then over.
//
// A player who does not spin within IdleBlocks loses the seat, see [Timeout], and with it the
// bond if they never spun: a seat keeps coins aside that others could play for.
//
// # Money
//
//	NetTreasury = Held - Reserved
//
// Reserved holds the limit of every seat that may spin, the most every spinning seat can
// get, and the bonds. The owner can withdraw only the rest. It is reported to deeds, so a
// marketplace can see it. While the deed is consigned nobody sits down, no seat gets a new
// limit and nothing is withdrawn; so NetTreasury can rise during a sale but not fall.
//
// # Limits to know
//
// WHOEVER HAS THE HOUSE'S SECRET NUMBERS CAN WIN EVERY SPIN, by trying texts. That costs the
// bankroll, not the players. Keep the secret on one machine and set a floor with [SetFloor].
// If it may have leaked, stop the program and call [Discard]: no seat from before gets a new
// limit. But each may still play one spin with the limit it has, and a thief wins it: up to a
// quarter of the bankroll in all. A floor protects only against limits given after it was set,
// so set it before you open. A spin is not refused even then, because a house that could refuse
// one could refuse every spin it dislikes.
//
// USE A RANDOM TEXT, and send a spin only when the last result is recorded.
//
// # Storage
//
// The chain takes a deposit for what a transaction stores and gives it to whoever frees it.
// The 24 seats and the list of results are written over and over, so little moves.
package roulette

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/p/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/cards"
	"gno.land/p/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/coinio"
	rules "gno.land/p/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/roulette"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/deeds/v2"
)

const (
	// Chip is the smallest chip in ugnot. Layouts count chips.
	Chip = int64(10_000)

	// Seats is how many players can sit. Each seat is stored by itself, so that what others
	// do can never make a spin dearer.
	Seats = 24

	// Bond is attached when sitting down and comes back with the first result.
	Bond = int64(100_000)

	// MaxSpins is how many numbers a ticket's chain has after its end.
	MaxSpins = int64(63)

	// RevealBlocks is how long the house may take to show a number: about 12 minutes,
	// enough to restart its program.
	RevealBlocks = int64(200)

	// SlowBlocks is how long a spin may wait for the present house before nobody else can sit
	// down.
	SlowBlocks = int64(20)

	// IdleBlocks is how long a player may take to spin: about six minutes.
	IdleBlocks = int64(100)

	// KeepResults is how many results [Results] remembers.
	KeepResults = int64(20)

	// A player's text is 16 to 64 random letters or digits.
	MinTextLen = 16
	MaxTextLen = 64
)

// The states of a seat.
const (
	Ready    = "ready"    // the player may spin
	Spinning = "spinning" // the house must answer
	Over     = "over"
)

// A slot stores one seat as one string: the first letter of its state, its due height in 19
// digits, and then every field.
type slot struct{ v string }

func (x *slot) is(state string) bool { return x.v != "" && x.v[0] == state[0] }

func (x *slot) due() int64 { return num(x.v[1:20]) }

// A seat is a player's place at the table.
type seat struct {
	player address
	id     int64  // the number of its ticket, which is never used again
	state  string // Ready, Spinning or Over
	step   int64  // spins made so far; a spin must name it
	at     int64  // height of the last Sit or Reveal: a spin comes later
	due    int64  // height: Timeout from here if ready, Concede if spinning
	number string // the house's last number, first the ticket itself; hex
	limit  int64  // ready: the most the next spin may cost the house
	least  int64  // the smallest spin
	bond   int64  // not yet returned
	aside  int64  // spinning: the most this spin can bring, or its stake if that is more
	stake  int64  // of the last spin
	bets   string // of the last spin
	text   string // of the last spin
	pocket int64  // of the last spin, -1 if there is none
	payout int64  // of the last spin
}

var (
	path string  // this realm's own path, as registered in deeds
	self address // this realm's coin address

	slots [Seats]*slot
	// index says who sits where: for each slot '+' if the seat is alive or '-', its number in
	// 19 digits and its player's address. Its length never changes.
	index string

	recent = avl.NewTree() // number mod KeepResults -> a result, as JSON

	numSeats int64 // ever taken
	results  int64 // ever recorded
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

// Sit takes a seat with one of the house's [Tickets], whose number becomes the seat's. Attach
// exactly the [Bond]. It returns the limit of the first spin. Not while the player has a seat,
// unless its time is over. mostLeast is the smallest spin the player saw: if the house has
// raised it since, the seat is refused, and with it a bond that only a larger spin would free.
func Sit(cur realm, ticket, mostLeast int64) int64 {
	player, amount := coinio.Receive(0, cur, Denom)
	if amount != Bond {
		panic("attach exactly the bond: " + itoa(Bond) + Denom)
	}
	if minSpin > mostLeast {
		panic("the smallest spin is " + itoa(minSpin) + Denom + " now; look at it again")
	}
	// A seat of the player's own whose time is over is no reason to wait for somebody to end it.
	if i := find(player); i >= 0 && slots[i].is(Ready) && runtime.ChainHeight() >= slots[i].due() {
		load(i).end(0, cur, i, "timeout")
	}
	assertOpen()
	i := place(player)
	s := &seat{player: player, id: ticket, state: Ready, number: takeTicket(ticket), bond: Bond, pocket: -1}
	theirs += Bond
	reserved += Bond
	if !s.refill(Held()) {
		panic("the bankroll cannot cover another seat now")
	}
	numSeats++
	s.save(i)
	deeds.Report(cross(cur), reserved)
	chain.Emit("Seated", "seat", itoa(s.id), "player", player.String(), "limit", itoa(s.limit))
	return s.limit
}

// Spin plays the attached coins. seat is the caller's seat and step the number of spins it has
// had, as [SeatJSON] shows them, so that a late transaction can never play twice. bets is a
// layout as the package roulette writes it, in chips of [Chip] ugnot that make exactly the
// attached coins. text is new randomness of the player's own.
//
// It is accepted whenever the seat is ready and the layout can cost the house no more than
// the seat's limit. Nothing else is looked at: see the package comment.
func Spin(cur realm, seat, step int64, bets, text string) {
	player, stake := coinio.Receive(0, cur, Denom)
	i, s := mustSeat(player, seat)
	if s.state != Ready {
		panic("wait for the ball")
	}
	if s.step != step {
		panic("this is spin " + itoa(s.step) + " of the seat, not " + itoa(step))
	}
	now := runtime.ChainHeight()
	if now <= s.at {
		panic("spin in a later block: a text that is public too early lets the house refuse it")
	}
	if now >= s.due {
		panic("the time for this spin is over")
	}
	assertText(text)
	if stake < s.least || stake%Chip != 0 {
		panic("a spin is at least " + itoa(s.least) + Denom + ", in chips of " + itoa(Chip))
	}
	best := rules.Best(rules.Parse(bets, stake/Chip)) * Chip
	if best-stake > s.limit {
		panic("this spin could win more than the seat's limit of " + itoa(s.limit) + Denom)
	}

	reserved -= s.limit
	s.limit = 0
	s.aside = best
	if stake > best { // it covers almost every number and cannot win
		s.aside = stake
	}
	reserved += s.aside
	theirs += stake
	s.state, s.step, s.due = Spinning, s.step+1, now+RevealBlocks
	s.stake, s.bets, s.text, s.pocket, s.payout = stake, bets, text, -1, 0
	s.save(i)
	deeds.Report(cross(cur), reserved)
	chain.Emit("Spun", "seat", itoa(s.id), "step", itoa(step), "stake", itoa(stake), "bets", bets, "text", text)
}

// Leave ends the caller's seat. Not while the ball rolls. The bond of a seat that never spun
// stays with the house.
func Leave(cur realm, seat int64) {
	i, s := mustSeat(cur.Previous().Address(), seat)
	if s.state != Ready {
		panic("wait for the ball")
	}
	s.end(0, cur, i, "left")
}

// Timeout ends the seat of a player who has not spun in time. Anyone may call it.
func Timeout(cur realm, player address, seat int64) {
	i, s := mustSeat(player, seat)
	if s.state != Ready {
		panic("this seat waits for the house, not for its player")
	}
	if runtime.ChainHeight() < s.due {
		panic("the player has until height " + itoa(s.due))
	}
	s.end(0, cur, i, "timeout")
}

// Concede pays a player whose spin the house has not answered for RevealBlocks, as if the ball
// had landed on their best number. Anyone may call it. The seat is over then.
func Concede(cur realm, player address, seat int64) {
	i, s := mustSeat(player, seat)
	if s.state != Spinning {
		panic("this seat waits for its player, not for the house")
	}
	if runtime.ChainHeight() < s.due {
		panic("the house has until height " + itoa(s.due))
	}
	best := rules.Best(rules.Parse(s.bets, s.stake/Chip)) * Chip
	due := s.settle(best, "conceded")
	s.state = Over
	s.save(i)
	deeds.Report(cross(cur), reserved)
	coinio.Payout(0, cur, s.player, Denom, due)
}

// --- the ball ---

// Reveal shows the house's next number for a seat that spins, finds the pocket and pays. Whoever
// knows the number may call it: only the right one is accepted. A number that has just been
// shown changes nothing and is no error, so that copying one of the house's numbers seldom
// spoils its transaction. It still does if the seat has gone on in between.
func Reveal(cur realm, player address, seat int64, number string) {
	i, s := mustSeat(player, seat)
	if s.number == number {
		return
	}
	if s.state != Spinning {
		panic("this seat waits for its player, not for the house")
	}
	n := parse(number)
	if sum := sha256.Sum256(n[:]); hex.EncodeToString(sum[:]) != s.number {
		panic("this is not the number the house sealed")
	}
	s.number = number
	s.pocket = int64(cards.NewRandom(n, Domain(s.id, s.step-1, s.bets, s.text)).Below(rules.Pockets))
	due := s.settle(rules.Payout(rules.Parse(s.bets, s.stake/Chip), int(s.pocket))*Chip, "")
	if s.step >= MaxSpins || !ours(s.id) || closed() != "" || !s.refill(Held()-due) {
		s.state = Over
	}
	s.save(i)
	deeds.Report(cross(cur), reserved)
	if due > 0 {
		coinio.Payout(0, cur, s.player, Denom, due)
	}
}

// Domain returns the text that separates one spin from every other. step counts from 0.
func Domain(seat, step int64, bets, text string) string {
	return "cosmicbull/roulette|" + path + "|" + itoa(seat) + "|" + itoa(step) + "|" + bets + "|" + text
}

// settle records what a spin brought and takes it off the books. It returns what the player
// gets now: that and, after the first spin, the bond.
func (s *seat) settle(payout int64, how string) (due int64) {
	reserved -= s.aside + s.bond
	theirs -= s.stake + s.bond
	due = payout + s.bond
	s.bond, s.aside, s.payout = 0, 0, payout
	staked += s.stake
	paid += payout
	recent.Set(pad(results%KeepResults), s.result(how))
	results++
	chain.Emit("Landed", "seat", itoa(s.id), "step", itoa(s.step-1), "player", s.player.String(), "pocket", itoa(s.pocket),
		"number", s.number, "stake", itoa(s.stake), "payout", itoa(payout), "how", how)
	return due
}

// refill makes a seat ready for its next spin and sets its limit aside; held is what the table
// holds when all is paid. It reports false, and changes nothing, if the bankroll cannot cover
// the smallest spin.
func (s *seat) refill(held int64) bool {
	limit := room(held)
	if limit < minSpin {
		return false
	}
	now := runtime.ChainHeight()
	s.state, s.at, s.due, s.limit, s.least = Ready, now, now+IdleBlocks, limit, minSpin
	reserved += limit
	return true
}

// end closes a ready seat. A bond that is still there belongs to the house now.
func (s *seat) end(_ int, rlm realm, i int, how string) {
	if !rlm.IsCurrent() {
		panic("end needs the current realm")
	}
	reserved -= s.limit + s.bond
	theirs -= s.bond
	chain.Emit("Ended", "seat", itoa(s.id), "player", s.player.String(), "how", how, "kept", itoa(s.bond))
	s.limit, s.bond, s.state = 0, 0, Over
	s.save(i)
	deeds.Report(cross(rlm), reserved)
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

// place finds a slot for a player who sits down: their last one, or any that is free.
func place(player address) int {
	free := -1
	for i := 0; i < Seats; i++ {
		alive, who := index[i*entryLen] == '+', index[i*entryLen+20:(i+1)*entryLen]
		if who == player.String() {
			if alive {
				panic("you have a seat already")
			}
			return i
		}
		if !alive && free < 0 {
			free = i
		}
	}
	if free < 0 {
		panic("the table is full")
	}
	return free
}

// find returns the slot of a player's seat, alive or over, or -1.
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
	alive := "+"
	if s.state == Over {
		alive = "-"
	}
	if entry := alive + pad(s.id) + s.player.String(); index[i*entryLen:(i+1)*entryLen] != entry {
		index = index[:i*entryLen] + entry + index[(i+1)*entryLen:]
	}
	slots[i].v = s.state[:1] + pad(s.due) + "|" + strings.Join([]string{
		s.player.String(), itoa(s.id), s.state, itoa(s.step), itoa(s.at), s.number, itoa(s.limit), itoa(s.least),
		itoa(s.bond), itoa(s.aside), itoa(s.stake), s.bets, s.text, itoa(s.pocket), itoa(s.payout),
	}, "|")
}

// load reads what save wrote. No field can contain the separator.
func load(i int) *seat {
	f := strings.Split(slots[i].v, "|")
	return &seat{
		due: slots[i].due(), player: address(f[1]), id: num(f[2]), state: f[3], step: num(f[4]), at: num(f[5]), number: f[6], limit: num(f[7]), least: num(f[8]),
		bond: num(f[9]), aside: num(f[10]), stake: num(f[11]), bets: f[12], text: f[13], pocket: num(f[14]), payout: num(f[15]),
	}
}

// alive returns the seats that are not over, those that wait longest first.
func alive(state string) []*seat {
	var out []*seat
	for i := 0; i < Seats; i++ {
		if !slots[i].is(state) {
			continue
		}
		s := load(i)
		at := len(out)
		for at > 0 && out[at-1].due > s.due {
			at--
		}
		out = append(out, nil)
		copy(out[at+1:], out[at:])
		out[at] = s
	}
	return out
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
