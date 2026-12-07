// Package undercup is liar's dice on gno.land, with dice nobody can see.
//
// A public chain shows everything it stores, so the realm never stores a
// hand. Each player publishes only the tip of a hash chain when they sit
// down, and reveals one link per round. Hands are rolled from those links with
// gno.land/p/nym-undercup001/cup, so nobody can choose their dice, and nobody
// can see anyone else's until the cups are lifted. The bidding rules live in
// gno.land/p/nym-undercup001/liarsdice.
//
// A game, from a wallet's point of view:
//
//	NewTable(seats, dice, turnSecs, tip)  host sits; coins sent are the buy-in
//	Join(id, tip)                         send the same buy-in to sit
//	Start(id)                             any seated player, 2 or more seated
//	Reveal(id, link)                      shake: everyone reveals link 1
//	Bid(id, qty, face) / Call(id)         in turn
//	Reveal(id, link)                      lift: everyone reveals the next link
//	Nudge(id)                             anyone, once a turn runs past its clock
//
// The last player with dice takes the pot.
package undercup

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nym-undercup001/cup"
)

const denom = "ugnot"

var (
	tables avl.Tree // key(id) -> *Table, every table ever opened
	live   avl.Tree // key(id) -> id, tables whose game is not over
	lastID int
)

// key pads an id so that tables sort by id inside the trees.
func key(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

func mustTable(id int) *Table {
	v := tables.Get(key(id))
	if v == nil {
		panic(errNoTable)
	}
	return v.(*Table)
}

func mustLink(s string) []byte {
	b, err := cup.Decode(s)
	if err != nil {
		panic(err)
	}
	return b
}

// takeBuyIn returns the ugnot attached to the call. The two checks belong
// together: only a direct wallet call (IsUserCall) guarantees that the coins
// in OriginSend actually landed at this realm.
func takeBuyIn(cur realm) int64 {
	if !cur.Previous().IsUserCall() {
		panic(errUserOnly)
	}
	var amt int64
	for _, c := range unsafe.OriginSend() {
		if c.Denom != denom {
			panic(errWrongPay)
		}
		amt += c.Amount
	}
	return amt
}

// noCoins refuses coins on calls that do not take any, so nothing gets
// stuck in the realm by mistake.
func noCoins() {
	if len(unsafe.OriginSend()) > 0 {
		panic(errCoinsHere)
	}
}

func pay(cur realm, outs []payout) {
	if len(outs) == 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	for _, p := range outs {
		if p.amount > 0 {
			b.SendCoins(cur.Address(), p.to, chain.Coins{{denom, p.amount}})
		}
	}
}

// track keeps the live index in step with a table's phase.
func track(t *Table) {
	if t.Phase == Over {
		live.Remove(key(t.ID))
	}
}

func now() int64 { return time.Now().Unix() }

func check(err error) {
	if err != nil {
		panic(err)
	}
}

func emit(action string, t *Table, attrs ...string) {
	all := append([]string{"table", strconv.Itoa(t.ID), "phase", t.Phase.String()}, attrs...)
	chain.Emit("undercup."+action, all...)
}

// NewTable opens a table and seats the caller. The ugnot sent with the call
// is the buy-in every other player must match (send nothing for a free
// table). tip is the hex tip of the caller's hash chain. Returns the id.
func NewTable(cur realm, seats, dice int, turnSecs int64, tip string) int {
	buyIn := takeBuyIn(cur)
	host := cur.Previous().Address()
	t, err := newTable(lastID+1, host, buyIn, seats, dice, turnSecs, mustLink(tip), now())
	check(err)
	lastID++
	tables.Set(key(t.ID), t)
	live.Set(key(t.ID), t.ID)
	emit("open", t, "host", host.String(), "buyin", strconv.FormatInt(buyIn, 10))
	return t.ID
}

// Join takes a seat. Send exactly the table's buy-in. The game starts by
// itself when the last seat is taken.
func Join(cur realm, id int, tip string) {
	paid := takeBuyIn(cur)
	t := mustTable(id)
	if paid != t.BuyIn {
		panic(errWrongPay)
	}
	player := cur.Previous().Address()
	check(t.join(player, mustLink(tip)))
	emit("join", t, "player", player.String())
	if len(t.Seats) == t.MaxSeats {
		check(t.start(player, now()))
		emit("start", t)
	}
}

// Leave gives up a seat before the game starts, and refunds the buy-in.
func Leave(cur realm, id int) {
	noCoins()
	t := mustTable(id)
	player := cur.Previous().Address()
	outs, err := t.leave(player, now())
	check(err)
	pay(cur, outs)
	track(t)
	emit("leave", t, "player", player.String())
}

// Start begins the game once at least two players are seated.
func Start(cur realm, id int) {
	noCoins()
	t := mustTable(id)
	check(t.start(cur.Previous().Address(), now()))
	emit("start", t)
}

// Reveal shows the next link of the caller's chain: while shaking, so the
// first round can be salted, and while lifting, so the caller's hand can be
// counted. The last reveal settles the round.
func Reveal(cur realm, id int, link string) {
	noCoins()
	t := mustTable(id)
	player := cur.Previous().Address()
	round := t.Round
	outs, err := t.reveal(player, mustLink(link), now())
	check(err)
	pay(cur, outs)
	track(t)
	emit("reveal", t, "player", player.String(), "round", strconv.Itoa(round))
}

// Bid claims that at least qty dice on the table show face (1s are wild).
func Bid(cur realm, id int, qty, face int) {
	noCoins()
	t := mustTable(id)
	player := cur.Previous().Address()
	check(t.bid(player, qty, face, now()))
	emit("bid", t, "player", player.String(), "qty", strconv.Itoa(qty), "face", strconv.Itoa(face))
}

// Call says the last bid is a lie. Everyone then lifts their cup.
func Call(cur realm, id int) {
	noCoins()
	t := mustTable(id)
	player := cur.Previous().Address()
	check(t.call(player, now()))
	emit("call", t, "player", player.String())
}

// Nudge moves a stalled game on once its clock has run out. Anyone may call
// it. Whoever the table was waiting for is out of the game.
func Nudge(cur realm, id int) {
	noCoins()
	t := mustTable(id)
	outs, err := t.nudge(now())
	check(err)
	pay(cur, outs)
	track(t)
	emit("nudge", t)
}
