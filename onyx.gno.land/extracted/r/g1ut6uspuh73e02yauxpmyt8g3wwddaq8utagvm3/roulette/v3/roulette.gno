// Realm roulette is a European roulette table where every player has a wheel of their own
// and makes each number together with the house, so that neither can choose it or know it
// beforehand. TEST TOKENS ONLY.
//
// This is the third version. An empty table costs nothing, and the game can be sold while people play: a sale does not close the table. The house needs a transaction for every answer. It pays for that itself, or
// asks the player who needs the answer for a fee.
//
// # Where a number comes from
//
// For every seat the house seals a chain of secret numbers, by publishing only its end:
//
//	n(500), n(499) = sha256(n(500)), ..., n(0) = sha256(n(1))
//
// Each spin brings the chips and a random text of the player's own. Only then does the house
// show its next number; the contract checks that it is the sealed one, and the pocket follows
// from both:
//
//	value  = the house's number
//	domain = "cosmicbull/roulette|" path "|" seat "|" step "|" bets "|" text
//	pocket = the first unbiased number below 37, see the package cards
//
// The house had fixed its number before the text existed, and the player chose the text
// without knowing the number.
//
// # Why the house cannot stop a spin
//
// A text is public before it is recorded. Whoever holds the house's numbers can compute the
// pocket at once, and a house that could still refuse the spin would refuse the good ones. So
// it cannot: when a player is seated, and again with every result, the contract sets aside
// the most the NEXT spin may cost, its limit, and writes the fee and the smallest spin into the seat.
// [Spin] looks at nothing but the player's own seat. Closing or selling the table, a new fee, new
// rules and other players do not touch it.
//
// # A seat
//
//	Ask(smallest spin)                the bond and the fee are attached
//	Accept(player, seat, end)         the house seals this seat's numbers: a limit
//	Spin(seat, step, bets, text)      the chips and the fee are attached
//	Reveal(player, seat, n)           the house's number: the pocket, and payment
//	Spin, Reveal, ...                 until the player leaves or stops
//
// By accepting, the house shows that it is there. A house that is not there accepts nobody, and
// after AskBlocks the player takes everything back. Until then only the house can end the ask, from
// then on only the others: so neither can make the other's transaction fail.
//
// After a result the seat gets a new limit, from the bankroll as it is then. It ends instead
// when the table has been opened, closed or sold since the seat was accepted, when whoever opened it may not run it any more, when the answer came after its time, when the bankroll
// cannot cover another spin, or when the chain has no numbers left.
//
// # When time is over
//
// Anyone may call [Timeout] then, and [Ask] does it for the player's own old seat and up to three others, those that hold coins of the house first. An ask nobody accepted goes back. A player
// who does not spin loses the seat, and with it the bond if they never spun: a seat keeps coins
// aside that others could play for. And a house that dislikes a pocket gains nothing by keeping silent: the
// player gets the best result of all 37 numbers, the fee and the bond.
//
// # Money
//
//	NetTreasury = Held - Reserved
//
// Reserved holds the limit of every seat that may spin, the most every spinning seat can
// get, the bonds, and the fees not yet earned. The owner can withdraw only the rest. It is reported to deeds, so a
// marketplace can see it.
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
// When the deed passes on, no seat gets a new limit. A seat that has one can still play one spin, and a spin that waits is still
// answered or paid as won, all out of what was reserved before. So from the purchase on
// NetTreasury cannot fall before the new owner opens the table, which they do with a secret of their own. What the seller leaves
// unanswered costs the new owner nothing that they had counted; and of what is set aside they should count nothing. A new owner who
// waits [AskBlocks] before they open is asked for no seat at the seller's terms.
//
// # Limits to know
//
// WHOEVER HAS THE HOUSE'S SECRET NUMBERS CAN WIN EVERY SPIN, by trying texts. That costs the
// bankroll, not the players. Keep the secret on one machine and set a floor with [SetFloor].
// If it may have leaked, stop the program and call [Close]: no seat from before gets a new
// limit. But each may still play one spin with the limit it has, and a thief wins it: up to a
// quarter, in all, of the bankroll from which these limits were given. A floor protects only against limits given after it was set,
// so set it before you open. A spin is not refused even then, because a house that could refuse
// one could refuse every spin it dislikes.
//
// USE A RANDOM TEXT, and send a spin only when the last result is recorded.
//
// # Storage
//
// The chain takes a deposit for what a transaction stores and gives it to whoever frees it.
// Only the 24 places are stored, each written over and over. What a spin adds is paid by its player.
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
	"gno.land/r/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/deeds/v2"
)

const (
	// Chip is the smallest chip in ugnot. Layouts count chips.
	Chip = int64(10_000)

	// Seats is how many players can sit. Each seat is stored by itself, so that what others
	// do at the table does not make a spin dearer.
	Seats = 24

	// Bond is attached with an ask. It comes back when the seat ends, unless the house accepted and the player never spun.
	Bond = int64(100_000)

	// MaxSpins is how many numbers a chain has after its end.
	MaxSpins = int64(500)

	// AskBlocks is how long only the house can end an ask: about a minute.
	AskBlocks = int64(20)

	// IdleBlocks is how long a player may take to spin: about six minutes.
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
	Ready = "ready" // the player may spin
	Waits = "waits" // the house must answer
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

// A seat is a player's place at the table.
type seat struct {
	player address
	id     int64   // never used again
	state  string  // Asked, Ready, Waits or Over
	step   int64   // spins made so far; a spin must name it
	at     int64   // height of the last Accept or result: a spin comes later
	due    int64   // height from which Timeout ends the state
	house  address // who opened the table, accepts, and gets the fees
	shift  int64   // the opening of the table in which that was
	number string  // the house's last number, first the end of the chain; hex
	limit  int64   // ready: the most the next spin may cost the house
	least  int64   // the smallest spin
	fee    int64   // of one answer
	bond   int64   // 0 once it is over
	aside  int64   // waiting: the most this spin can bring, or its stake if that is more
	stake  int64   // of the last spin
	bets   string  // of the last spin
	text   string  // of the last spin
	pocket int64   // of the last spin, -1 if the house has not shown it
	payout int64   // of the last spin
}

var (
	path string  // this realm's own path, as registered in deeds
	self address // this realm's coin address

	slots [Seats]*slot
	// index says who sits where: for each slot '+' if the seat is taken or '-', its number in
	// 19 digits and its player's address. Its length never changes.
	index string

	nextSeat int64
	results  int64
	last     string // the pockets of the last results in two digits each, newest first
)

const (
	entryLen = 1 + 19 + 40
	keepLast = 20
)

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

// Ask asks for a seat and returns its number. Attach exactly the [Bond] and the [Fee] together. mostLeast is the
// smallest spin the player saw: if the house has raised it since, the ask is refused. The fee
// and the smallest spin hold for the first spin, whatever the house changes meanwhile. Not
// while the player has a seat, unless its time is over.
func Ask(cur realm, mostLeast int64) int64 {
	player, amount := coinio.Receive(0, cur, Denom)
	if amount != Bond+fee {
		panic("attach exactly the bond and the fee: " + itoa(Bond+fee) + Denom)
	}
	if minSpin > mostLeast {
		panic("the smallest spin is " + itoa(minSpin) + Denom + " now; look at it again")
	}
	if why := closed(); why != "" {
		panic(why)
	}
	theirs += amount
	reserved += amount
	own := find(player)
	if own >= 0 && slots[own].late() {
		load(own).timeout(0, cur, own)
	}
	for _, i := range clearable(own) {
		load(i).timeout(0, cur, i)
	}
	if room(Held(), reserved) < minSpin {
		panic(noRoom)
	}
	i := place(player)
	s := &seat{player: player, id: nextSeat, state: Asked, due: runtime.ChainHeight() + AskBlocks,
		house: house, number: strings.Repeat("0", 64), least: minSpin, fee: fee, bond: Bond, pocket: -1}
	nextSeat++
	s.save(i)
	deeds.Report(cross(cur), reserved)
	chain.Emit("Asked", "seat", itoa(s.id), "player", player.String(), "fee", itoa(s.fee))
	return s.id
}

// Spin plays the attached coins, less the seat's fee. seat is the caller's seat and step the number of spins it has
// had, as [SeatJSON] shows them, so that a late transaction can never play twice. bets is a
// layout as the package roulette writes it, in chips of [Chip] ugnot that make exactly the
// stake. text is new randomness of the player's own.
//
// It is accepted whenever the seat is ready and the layout can cost the house no more than
// the seat's limit. Nothing else is looked at: see the package comment.
func Spin(cur realm, seat, step int64, bets, text string) {
	player, stake := coinio.Receive(0, cur, Denom)
	i, s := mustSeat(player, seat)
	if s.state != Ready {
		panic("this seat waits for the house")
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
	if stake -= s.fee; stake < s.least || stake%Chip != 0 {
		panic("a spin is at least " + itoa(s.least) + Denom + ", in chips of " + itoa(Chip) + ", and the fee of " + itoa(s.fee))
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
	reserved += s.aside + s.fee
	theirs += stake + s.fee
	s.state, s.step, s.due = Waits, s.step+1, now+RevealBlocks
	s.stake, s.bets, s.text, s.pocket, s.payout = stake, bets, text, -1, 0
	s.save(i)
	deeds.Report(cross(cur), reserved)
	chain.Emit("Spun", "seat", itoa(s.id), "step", itoa(step), "stake", itoa(stake), "bets", bets, "text", text)
}

// Leave ends the caller's seat and pays the bond back, or leaves it with the house if they never spun.
// Not while the ball rolls. An ask can be taken back, with everything, once the house has let
// its time pass.
func Leave(cur realm, seat int64) {
	i, s := mustSeat(cur.Previous().Address(), seat)
	switch s.state {
	case Waits:
		panic("wait for the ball")
	case Asked:
		assertLate(s)
	}
	s.end(0, cur, i, "left")
}

// Timeout ends what a seat waits for, once its time is over. Anyone may call it. An ask goes
// back; a player who does not spin loses the seat; and a player the house does not answer is
// paid as if the ball had landed on their best number.
func Timeout(cur realm, player address, seat int64) {
	i, s := mustSeat(player, seat)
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
	if s.state != Waits {
		s.end(0, rlm, i, "timeout")
		return
	}
	best := rules.Best(rules.Parse(s.bets, s.stake/Chip)) * Chip
	due := s.settle(best, "conceded") + s.fee + s.release()
	s.save(i)
	deeds.Report(cross(rlm), reserved)
	coinio.Payout(0, rlm, s.player, Denom, due)
}

// --- the ball ---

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

// Reveal shows the house's next number for a seat that spins, finds the pocket and pays. Whoever
// knows the number may call it: only the right one is accepted, and the fee goes to whoever accepted
// the seat. The last number shown again, or one for a seat that is gone, changes nothing and is
// no error, so that nobody can spoil the house's transaction by copying a number from it.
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
	late := runtime.ChainHeight() >= s.due // it still counts, but the seat ends: nobody can come back to it much later
	s.number = number
	s.pocket = int64(cards.NewRandom(n, Domain(s.id, s.step-1, s.bets, s.text)).Below(rules.Pockets))
	earned := s.fee
	due := s.settle(rules.Payout(rules.Parse(s.bets, s.stake/Chip), int(s.pocket))*Chip, "")
	if late || s.step >= MaxSpins || s.shift != shift || !isOpen() || !s.refill(Held()-due-earned, minSpin, fee) {
		due += s.release()
	}
	s.save(i)
	deeds.Report(cross(cur), reserved)
	pay(0, cur, s.player, due)
	pay(0, cur, s.house, earned)
}

// Domain returns the text that separates one spin from every other. step counts from 0.
func Domain(seat, step int64, bets, text string) string {
	return "cosmicbull/roulette|" + path + "|" + itoa(seat) + "|" + itoa(step) + "|" + bets + "|" + text
}

// settle records what a spin brought and takes it and its fee off the books. It returns the payout.
func (s *seat) settle(payout int64, how string) int64 {
	reserved -= s.aside + s.fee
	theirs -= s.stake + s.fee
	s.aside, s.payout, s.at = 0, payout, runtime.ChainHeight()
	staked += s.stake
	paid += payout
	results++
	if how == "" {
		if last = pad(s.pocket)[17:] + last; len(last) > 2*keepLast {
			last = last[:2*keepLast]
		}
	}
	chain.Emit("Landed", "seat", itoa(s.id), "step", itoa(s.step-1), "player", s.player.String(), "pocket", itoa(s.pocket),
		"number", s.number, "stake", itoa(s.stake), "payout", itoa(payout), "how", how)
	return payout
}

// refill makes a seat ready for its next spin, with the smallest spin and the fee that hold for it, and
// sets its limit aside; held is what the table holds when all is paid. It reports false, and
// changes nothing, if the bankroll cannot cover the smallest spin.
func (s *seat) refill(held, least, fee int64) bool {
	limit := room(held, reserved)
	if limit < least {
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
			if i != own && slots[i].late() && slots[i].is(Asked) == asks {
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
	taken := "+"
	if s.state == Over {
		taken = "-"
	}
	if entry := taken + pad(s.id) + s.player.String(); index[i*entryLen:(i+1)*entryLen] != entry {
		index = index[:i*entryLen] + entry + index[(i+1)*entryLen:]
	}
	slots[i].v = s.state[:1] + pad(s.due) + "|" + strings.Join([]string{
		s.player.String(), itoa(s.id), s.state, itoa(s.step), itoa(s.at), s.house.String(), itoa(s.shift), s.number, itoa(s.limit), itoa(s.least),
		itoa(s.fee), itoa(s.bond), itoa(s.aside), itoa(s.stake), s.bets, s.text, itoa(s.pocket), itoa(s.payout),
	}, "|")
}

// load reads what save wrote. No field can contain the separator.
func load(i int) *seat {
	f := strings.Split(slots[i].v, "|")
	return &seat{
		due: slots[i].due(), player: address(f[1]), id: num(f[2]), state: f[3], step: num(f[4]), at: num(f[5]), house: address(f[6]), shift: num(f[7]),
		number: f[8], limit: num(f[9]), least: num(f[10]), fee: num(f[11]), bond: num(f[12]), aside: num(f[13]), stake: num(f[14]),
		bets: f[15], text: f[16], pocket: num(f[17]), payout: num(f[18]),
	}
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
