package undercup

import (
	"errors"
	"strconv"
	"strings"

	"gno.land/p/nym-undercup001/cup"
	ld "gno.land/p/nym-undercup001/liarsdice"
)

// Phase is where a table is in its game.
type Phase int

const (
	// Seating: players sit down and pay the buy-in. Anyone seated may leave
	// for a refund until the game starts.
	Seating Phase = iota
	// Shaking: every player reveals the first link of their chain. Those
	// links salt the first round, so nobody knows any hand before this ends.
	Shaking
	// Bidding: players bid in turn, or call the last bid a lie.
	Bidding
	// Lifting: a bid was called. Every player in the hand reveals their next
	// link, which shows their dice; the last reveal settles the round.
	Lifting
	// Over: the game has a winner, or was cancelled or abandoned.
	Over
)

func (p Phase) String() string {
	switch p {
	case Seating:
		return "seating"
	case Shaking:
		return "shaking"
	case Bidding:
		return "bidding"
	case Lifting:
		return "lifting"
	case Over:
		return "over"
	}
	return "unknown"
}

const (
	MinSeats     = 2
	MaxSeats     = 6
	MaxStartDice = 5
	MinTurnSecs  = 30
	MaxTurnSecs  = 7 * 24 * 60 * 60
	MaxBuyIn     = 1_000_000_000_000 // 1,000,000 GNOT; keeps every pot inside int64
)

// Why a seat left the game. Stored as small numbers to keep tables cheap.
const (
	In          = 0
	LostDice    = 1 // lost the last die
	ClockBid    = 2 // ran out the clock while bidding
	NeverShook  = 3 // never revealed the first link
	NeverLifted = 4 // never revealed during a lift
)

// How a round ended.
const (
	BidHeld      = 0 // the count reached the bid: the caller loses a die
	BidLied      = 1 // the count fell short: the bidder loses a die
	VoidClockBid = 2 // a player ran out the clock while bidding
	VoidNoLift   = 3 // a player never lifted their cup
)

// How a game ended.
const (
	Playing      = 0
	LastCup      = 1 // one player had dice left
	EveryoneLeft = 2 // everyone left before the start
	EveryoneAway = 3 // everyone ran out the clock; the pot was split
)

var (
	errNoTable    = errors.New("undercup: no such table")
	errPhase      = errors.New("undercup: not now: the table is in another phase")
	errNotSeated  = errors.New("undercup: you are not playing at this table")
	errSeated     = errors.New("undercup: you already have a seat here")
	errFull       = errors.New("undercup: the table is full")
	errNotTurn    = errors.New("undercup: it is not your turn")
	errNoBid      = errors.New("undercup: there is no bid to call yet")
	errShown      = errors.New("undercup: you already lifted your cup this round")
	errOutOfHand  = errors.New("undercup: you are out of this game")
	errBadLink    = errors.New("undercup: that link does not follow your last one")
	errTooFew     = errors.New("undercup: at least 2 players are needed to start")
	errNotLate    = errors.New("undercup: nobody has run out the clock yet")
	errBadSeats   = errors.New("undercup: seats must be 2 to 6")
	errBadDice    = errors.New("undercup: dice per player must be 1 to 5")
	errBadTurn    = errors.New("undercup: turn time must be 30 seconds to 7 days")
	errBadBuyIn   = errors.New("undercup: buy-in out of range")
	errWrongPay   = errors.New("undercup: send exactly the buy-in, in ugnot")
	errCoinsHere  = errors.New("undercup: this call takes no coins")
	errUserOnly   = errors.New("undercup: call this directly from your wallet")
	errNotStarted = errors.New("undercup: the game has not started")
)

// Seat is one player at a table.
type Seat struct {
	Player address
	Dice   int    // dice still in the player's cup
	Link   string // last revealed link of the player's chain (32 raw bytes); the tip at first
	Step   int    // position of Link in the chain, 0 for the tip
	Shown  bool   // revealed during the current shake or lift
	Out    int    // In, or why the player left the game
}

// RoundLog keeps a finished round so anyone can re-check it.
type RoundLog struct {
	Round   int
	Salt    string // 32 raw bytes
	Bids    string // 3 bytes per bid: seat, quantity, face
	BidQty  int    // the bid that was called; 0 if the round was void
	BidFace int
	Bidder  int
	Caller  int
	Links   string // 32 raw bytes per seat, all zero for a seat that revealed nothing; "" if nobody did
	Hands   string // per seat, the dice as digits, seats separated by "|"
	Count   int    // dice counting toward the called face
	Loser   int    // seat that lost a die, -1 if the round was void
	Result  int
}

// Table is one game of liar's dice. Times are unix seconds of block time.
type Table struct {
	ID        int
	Host      address
	BuyIn     int64 // ugnot per seat
	MaxSeats  int
	StartDice int
	TurnSecs  int64
	Seats     []*Seat
	Phase     Phase
	Round     int
	Salt      string // salt of the current round's hands, 32 raw bytes
	BidQty    int
	BidFace   int
	Bidder    int    // seat holding the current bid, -1 if none
	Turn      int    // seat to bid or call
	Caller    int    // seat that called, while lifting
	Bids      string // this round's bids, as in RoundLog
	Deadline  int64
	Pot       int64
	Winner    int // seat, -1 if none
	Rounds    []*RoundLog
	Created   int64
	Ended     int64
	End       int // how the game ended
}

// BidEntry is one bid in a round, decoded.
type BidEntry struct {
	Seat int
	Bid  ld.Bid
}

// payout is coins the realm owes someone once a call succeeds.
type payout struct {
	to     address
	amount int64
}

func (s *Seat) in() bool { return s.Out == In }

// CurrentBid returns the bid standing on the table.
func (t *Table) CurrentBid() ld.Bid { return ld.Bid{Qty: t.BidQty, Face: t.BidFace} }

// BidList returns this round's bids in order.
func (t *Table) BidList() []BidEntry { return decodeBids(t.Bids) }

// CalledBid returns the bid that was called in a round.
func (r *RoundLog) CalledBid() ld.Bid { return ld.Bid{Qty: r.BidQty, Face: r.BidFace} }

// LinkOf returns the link a seat revealed in a round's lift, or nil.
func (r *RoundLog) LinkOf(seat int) []byte {
	lo, hi := seat*cup.Size, (seat+1)*cup.Size
	if hi > len(r.Links) {
		return nil
	}
	b := []byte(r.Links[lo:hi])
	for _, x := range b {
		if x != 0 {
			return b
		}
	}
	return nil
}

// HandOf returns the dice a seat showed in a round's lift, or nil.
func (r *RoundLog) HandOf(seat int) []int {
	if r.Hands == "" {
		return nil
	}
	parts := strings.Split(r.Hands, "|")
	if seat >= len(parts) || parts[seat] == "" {
		return nil
	}
	hand := make([]int, len(parts[seat]))
	for i, c := range parts[seat] {
		hand[i] = int(c - '0')
	}
	return hand
}

func encodeBid(seat int, b ld.Bid) string {
	return string([]byte{byte(seat), byte(b.Qty), byte(b.Face)})
}

func decodeBids(s string) []BidEntry {
	out := make([]BidEntry, 0, len(s)/3)
	for i := 0; i+2 < len(s); i += 3 {
		out = append(out, BidEntry{Seat: int(s[i]), Bid: ld.Bid{Qty: int(s[i+1]), Face: int(s[i+2])}})
	}
	return out
}

func newTable(id int, host address, buyIn int64, seats, dice int, turnSecs int64, tip []byte, now int64) (*Table, error) {
	if seats < MinSeats || seats > MaxSeats {
		return nil, errBadSeats
	}
	if dice < 1 || dice > MaxStartDice {
		return nil, errBadDice
	}
	if turnSecs < MinTurnSecs || turnSecs > MaxTurnSecs {
		return nil, errBadTurn
	}
	if buyIn < 0 || buyIn > MaxBuyIn {
		return nil, errBadBuyIn
	}
	t := &Table{
		ID:        id,
		Host:      host,
		BuyIn:     buyIn,
		MaxSeats:  seats,
		StartDice: dice,
		TurnSecs:  turnSecs,
		Phase:     Seating,
		Bidder:    -1,
		Caller:    -1,
		Winner:    -1,
		Created:   now,
	}
	t.sit(host, tip)
	return t, nil
}

func (t *Table) sit(player address, tip []byte) {
	t.Seats = append(t.Seats, &Seat{Player: player, Dice: t.StartDice, Link: string(tip)})
	t.Pot += t.BuyIn
}

// SeatOf returns the seat of player, or -1.
func (t *Table) SeatOf(player address) int {
	for i, s := range t.Seats {
		if s.Player == player {
			return i
		}
	}
	return -1
}

// InHand returns the seats still playing, in seat order.
func (t *Table) InHand() []int {
	var out []int
	for i, s := range t.Seats {
		if s.in() {
			out = append(out, i)
		}
	}
	return out
}

// TotalDice is the number of dice still on the table.
func (t *Table) TotalDice() int {
	n := 0
	for _, s := range t.Seats {
		if s.in() {
			n += s.Dice
		}
	}
	return n
}

// next returns the first seat after from, going round the table, that is
// still in the hand. It returns from itself only if nobody else is.
func (t *Table) next(from int) int {
	n := len(t.Seats)
	for k := 1; k <= n; k++ {
		i := (from + k) % n
		if t.Seats[i].in() {
			return i
		}
	}
	return from
}

func (t *Table) label(round int) string {
	return "undercup:" + strconv.Itoa(t.ID) + ":" + strconv.Itoa(round)
}

func (t *Table) startClock(now int64) {
	t.Deadline = now + t.TurnSecs
}

func (t *Table) join(player address, tip []byte) error {
	if t.Phase != Seating {
		return errPhase
	}
	if t.SeatOf(player) >= 0 {
		return errSeated
	}
	if len(t.Seats) >= t.MaxSeats {
		return errFull
	}
	t.sit(player, tip)
	return nil
}

func (t *Table) leave(player address, now int64) ([]payout, error) {
	if t.Phase != Seating {
		return nil, errPhase
	}
	i := t.SeatOf(player)
	if i < 0 {
		return nil, errNotSeated
	}
	t.Seats = append(t.Seats[:i], t.Seats[i+1:]...)
	t.Pot -= t.BuyIn
	if len(t.Seats) == 0 {
		t.Phase = Over
		t.Ended = now
		t.End = EveryoneLeft
	}
	return []payout{{player, t.BuyIn}}, nil
}

func (t *Table) start(player address, now int64) error {
	if t.Phase != Seating {
		return errPhase
	}
	if t.SeatOf(player) < 0 {
		return errNotSeated
	}
	if len(t.Seats) < MinSeats {
		return errTooFew
	}
	t.Phase = Shaking
	t.startClock(now)
	for _, s := range t.Seats {
		statsOf(s.Player).Games++
	}
	return nil
}

// reveal takes the next link of player's chain. When it is the last one the
// phase waits for, it settles the shake or the lift.
func (t *Table) reveal(player address, link []byte, now int64) ([]payout, error) {
	if t.Phase != Shaking && t.Phase != Lifting {
		return nil, errPhase
	}
	i := t.SeatOf(player)
	if i < 0 {
		return nil, errNotSeated
	}
	s := t.Seats[i]
	if !s.in() {
		return nil, errOutOfHand
	}
	if s.Shown {
		return nil, errShown
	}
	if !cup.Follows(link, []byte(s.Link)) {
		return nil, errBadLink
	}
	s.Link = string(link)
	s.Step++
	s.Shown = true
	for _, j := range t.InHand() {
		if !t.Seats[j].Shown {
			return nil, nil
		}
	}
	if t.Phase == Shaking {
		return t.settleShake(now), nil
	}
	return t.settleLift(now), nil
}

// shownLinks returns the links of the seats that revealed in the current
// shake or lift, in seat order, and clears their flags.
func (t *Table) shownLinks() [][]byte {
	var links [][]byte
	for _, s := range t.Seats {
		if s.Shown {
			links = append(links, []byte(s.Link))
			s.Shown = false
		}
	}
	return links
}

func (t *Table) settleShake(now int64) []payout {
	t.Round = 1
	salt := cup.Salt(t.label(1), t.shownLinks())
	t.Salt = string(salt)
	in := t.InHand()
	t.Turn = in[int(salt[0])%len(in)] // the salt also picks who opens
	t.newRound(now)
	return nil
}

func (t *Table) newRound(now int64) {
	t.Phase = Bidding
	t.BidQty, t.BidFace = 0, 0
	t.Bidder = -1
	t.Caller = -1
	t.Bids = ""
	t.startClock(now)
}

func (t *Table) bid(player address, qty, face int, now int64) error {
	if t.Phase != Bidding {
		return errPhase
	}
	i := t.SeatOf(player)
	if i < 0 {
		return errNotSeated
	}
	if i != t.Turn {
		return errNotTurn
	}
	b := ld.Bid{Qty: qty, Face: face}
	if err := ld.Check(t.CurrentBid(), b, t.TotalDice()); err != nil {
		return err
	}
	t.BidQty, t.BidFace = qty, face
	t.Bidder = i
	t.Bids += encodeBid(i, b)
	t.Turn = t.next(i)
	t.startClock(now)
	statsOf(player).Bids++
	return nil
}

func (t *Table) call(player address, now int64) error {
	if t.Phase != Bidding {
		return errPhase
	}
	i := t.SeatOf(player)
	if i < 0 {
		return errNotSeated
	}
	if i != t.Turn {
		return errNotTurn
	}
	if t.Bidder < 0 {
		return errNoBid
	}
	t.Caller = i
	t.Phase = Lifting
	t.startClock(now)
	statsOf(player).Calls++
	return nil
}

// settleLift rolls every revealed hand, counts the called face and takes a
// die from whoever was wrong.
func (t *Table) settleLift(now int64) []payout {
	log, hands := t.liftLog()
	log.Count = ld.Count(hands, t.BidFace)
	if log.Count >= t.BidQty {
		log.Loser = t.Caller
		log.Result = BidHeld
	} else {
		log.Loser = t.Bidder
		log.Result = BidLied
		statsOf(t.Seats[t.Caller].Player).CallsRight++
		statsOf(t.Seats[t.Bidder].Player).Caught++
	}
	loser := t.Seats[log.Loser]
	loser.Dice--
	if loser.Dice == 0 {
		loser.Out = LostDice
	}
	t.Rounds = append(t.Rounds, log)
	return t.afterLift(log.Loser, now)
}

// liftLog records the revealed links and hands of the current round, and
// returns the hands that were shown.
func (t *Table) liftLog() (*RoundLog, [][]int) {
	log := &RoundLog{
		Round:   t.Round,
		Salt:    t.Salt,
		Bids:    t.Bids,
		BidQty:  t.BidQty,
		BidFace: t.BidFace,
		Bidder:  t.Bidder,
		Caller:  t.Caller,
		Loser:   -1,
	}
	var links, hands strings.Builder
	var shown [][]int
	zero := string(make([]byte, cup.Size))
	for i, s := range t.Seats {
		if i > 0 {
			hands.WriteString("|")
		}
		if !s.Shown {
			links.WriteString(zero)
			continue
		}
		links.WriteString(s.Link)
		hand := cup.Roll([]byte(s.Link), []byte(t.Salt), s.Dice)
		for _, d := range hand {
			hands.WriteByte(byte('0' + d))
		}
		shown = append(shown, hand)
	}
	log.Links = links.String()
	log.Hands = hands.String()
	return log, shown
}

// afterLift salts the next round from the links just revealed, then either
// ends the game or opens the next round with from to bid first (or the seat
// after it, if from is out).
func (t *Table) afterLift(from int, now int64) []payout {
	links := t.shownLinks()
	in := t.InHand()
	switch len(in) {
	case 0:
		return nil // only reachable from nudge, which handles it
	case 1:
		return t.finish(in[0], now)
	}
	t.Round++
	t.Salt = string(cup.Salt(t.label(t.Round), links))
	if !t.Seats[from].in() {
		from = t.next(from)
	}
	t.Turn = from
	t.newRound(now)
	return nil
}

func (t *Table) finish(winner int, now int64) []payout {
	t.Phase = Over
	t.Winner = winner
	t.Ended = now
	t.End = LastCup
	st := statsOf(t.Seats[winner].Player)
	st.Wins++
	if t.Pot == 0 {
		return nil
	}
	pot := t.Pot
	t.Pot = 0
	st.Won += pot
	return []payout{{t.Seats[winner].Player, pot}}
}

// nudge ends a turn that ran past its deadline. Whoever the table was
// waiting for is out, and the game moves on without them.
func (t *Table) nudge(now int64) ([]payout, error) {
	switch t.Phase {
	case Seating, Over:
		return nil, errNotStarted
	}
	if now <= t.Deadline {
		return nil, errNotLate
	}
	if t.Phase == Bidding {
		late := t.Turn
		t.Seats[late].Out = ClockBid
		t.Rounds = append(t.Rounds, &RoundLog{
			Round: t.Round, Salt: t.Salt, Bids: t.Bids, BidQty: t.BidQty, BidFace: t.BidFace,
			Bidder: t.Bidder, Caller: -1, Loser: -1, Result: VoidClockBid,
		})
		in := t.InHand()
		if len(in) == 1 {
			return t.finish(in[0], now), nil
		}
		// Nobody revealed anything, so the hands stay as they were and the
		// round starts over without the late player.
		t.Turn = t.next(late)
		t.newRound(now)
		return nil, nil
	}

	// Shaking or lifting: everyone who has not revealed is out.
	waitedFor := t.InHand()
	for _, i := range waitedFor {
		s := t.Seats[i]
		if !s.Shown {
			if t.Phase == Shaking {
				s.Out = NeverShook
			} else {
				s.Out = NeverLifted
			}
		}
	}
	in := t.InHand()
	if len(in) == 0 {
		return t.split(waitedFor, now), nil
	}
	if t.Phase == Shaking {
		if len(in) == 1 {
			t.shownLinks()
			return t.finish(in[0], now), nil
		}
		return t.settleShake(now), nil
	}
	// A hand is missing, so the call cannot be counted: the round is void and
	// nobody else loses a die.
	log, _ := t.liftLog()
	log.Result = VoidNoLift
	t.Rounds = append(t.Rounds, log)
	return t.afterLift(t.Caller, now), nil
}

// split shares the pot among seats when every one of them walked away.
func (t *Table) split(seats []int, now int64) []payout {
	t.Phase = Over
	t.Ended = now
	t.End = EveryoneAway
	if t.Pot == 0 || len(seats) == 0 {
		return nil
	}
	share := t.Pot / int64(len(seats))
	rest := t.Pot - share*int64(len(seats))
	out := make([]payout, 0, len(seats))
	for k, i := range seats {
		amt := share
		if k == 0 {
			amt += rest
		}
		if amt > 0 {
			out = append(out, payout{t.Seats[i].Player, amt})
		}
	}
	t.Pot = 0
	return out
}

// outText says why a seat left the game.
func outText(code int) string {
	switch code {
	case LostDice:
		return "lost the last die"
	case ClockBid:
		return "ran out the clock"
	case NeverShook:
		return "never shook the cup"
	case NeverLifted:
		return "never lifted the cup"
	}
	return ""
}

// resultText says how a round ended.
func resultText(code int) string {
	switch code {
	case BidHeld:
		return "the bid held"
	case BidLied:
		return "the bid was a lie"
	case VoidClockBid:
		return "void: a player ran out the clock while bidding"
	case VoidNoLift:
		return "void: a player never lifted the cup"
	}
	return ""
}

// endText says how a game ended.
func endText(code int) string {
	switch code {
	case LastCup:
		return "last cup standing"
	case EveryoneLeft:
		return "everyone left before the game started"
	case EveryoneAway:
		return "everyone walked away; the pot was split"
	}
	return ""
}
