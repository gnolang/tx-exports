// Package hippodrome is the Marlowe Hippodrome: pari-mutuel chariot races
// between the eight houses' teams, in Gold, run on chain.
//
//   - CallRace (anyone, once the last race is settled) opens BetTime of betting.
//   - Bet backs a house's team before the off.
//   - StartRace (anyone, after the off) draws the seed, so nobody who bet could
//     know how it runs. A whip or a settle starts it too if nobody has.
//   - Whip (bettors, three a race, in the first WhipTime after the start) costs
//     whipCost Gold for the season pot and is favour for the whipper's house.
//     It lands on the tick the race has reached (tenths of a second).
//   - Settle (anyone, once the whip window has closed) runs the whole race in
//     gno.land/p/…/vael/chariot, the same simulator the browser draws from.
//     The takeout (5%) goes to the season pot; the winners share the rest. If
//     nobody backed the winner, all of it goes to the pot.
//   - ClaimRace pays a winning ticket payout * yourBet / winnerPool.
//
// Every race is kept with its seed and whips, so anyone can run it again and
// get the same order to the millisecond.
package hippodrome

import (
	"chain"
	"strconv"
	"strings"
	"time"

	"chain/runtime"
	"crypto/sha256"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ownable/v0"

	"gno.land/p/g1luxa504d5zy5h4k8kclherhpf98umtjnm46y5z/vael/chariot"
	"gno.land/r/g1luxa504d5zy5h4k8kclherhpf98umtjnm46y5z/vael"
)

const (
	Houses      = 8
	BetTime     = 90 * time.Second
	WhipTime    = 40 * time.Second
	WhipsPerRun = 3
	MaxWhips    = 96 // a bound on whips in one race, so Settle has a bounded cost
	RaceKeep    = 100
	TakeoutBps  = 500
)

type Race struct {
	N         int
	Seed      uint32
	Laps      int
	Started   bool
	Settled   bool
	Swept     bool
	CalledAt  time.Time
	OffAt     time.Time
	StartedAt time.Time
	Pools     [Houses]int64
	Payout    int64 // what the winners share
	Claimed   int64
	Result    chariot.Result
	Whips     []chariot.Whip
	tickets   *avl.Tree // address -> *Ticket
}

type Ticket struct {
	Bets    [Houses]int64
	Whips   int
	Claimed bool
}

var (
	owner    = ownable.NewWithAddress("g1luxa504d5zy5h4k8kclherhpf98umtjnm46y5z")
	whipCost = int64(10)
	minBet   = int64(10)
	races    = avl.NewTree() // padded race number -> *Race
	count    int
	held     int64 // Gold this realm owes: open pools and unclaimed payouts
	pool     [32]byte
	self     address
	feed     []string // the last FeedKeep moves, as JSON objects
)

// FeedKeep is how many recent bets, whips and claims FeedJSON returns.
const FeedKeep = 60

// note keeps a move for the feed: kind, player, race, house, amount, tick.
func note(kind string, who address, n, house int, amount int64, tick int) {
	e := `{"kind":"` + kind + `","who":"` + who.String() + `","name":"` + vael.NameOf(who) + `","race":` + itoa(n) +
		`,"house":` + itoa(house) + `,"amount":` + itoa64(amount) + `,"tick":` + itoa(tick) +
		`,"height":` + strconv.FormatInt(runtime.ChainHeight(), 10) + `,"at":` + itoa64(time.Now().Unix()) + `}`
	feed = append(feed, e)
	if len(feed) > FeedKeep {
		feed = feed[len(feed)-FeedKeep:]
	}
}

// FeedJSON is the last FeedKeep bets, whips and claims by anyone, oldest first.
func FeedJSON() string { return "[" + strings.Join(feed, ",") + "]" }

func init(cur realm) { self = cur.Address() }

// LapsOf is the laps of race n: the seven cups, in turn.
func LapsOf(n int) int { return [7]int{3, 2, 3, 1, 2, 3, 2}[n%7] }

// CallRace opens the next race for betting. Returns its number.
func CallRace(cur realm) int {
	caller(cur)
	n := count
	if n > 0 && !raceOf(n-1).Settled {
		panic("the last race isn't settled")
	}
	if n >= RaceKeep {
		sweep(cur, n-RaceKeep)
	}
	now := time.Now()
	r := &Race{N: n, Laps: LapsOf(n), CalledAt: now, OffAt: now.Add(BetTime), tickets: avl.NewTree()}
	races.Set(pad(n), r)
	count = n + 1
	chain.Emit("RaceCalled", "race", itoa(n), "laps", itoa(r.Laps), "off", itoa64(r.OffAt.Unix()))
	return n
}

// Bet backs house's team in race n with amount Gold, before the off.
func Bet(cur realm, n, house int, amount int64) {
	who := caller(cur)
	checkHouse(house)
	if amount < minBet {
		panic("the least bet is " + itoa64(minBet) + " Gold")
	}
	r := raceOf(n)
	if !time.Now().Before(r.OffAt) {
		panic("betting has closed")
	}
	vael.Collect(cross(cur), who, amount)
	held += amount
	r.Pools[house] += amount
	t, fresh := ticketOf(r, who)
	t.Bets[house] += amount
	if fresh {
		vael.MarkRaced(cross(cur), who)
	}
	note("bet", who, n, house, amount, 0)
	chain.Emit("Bet", "race", itoa(n), "player", who.String(), "house", itoa(house), "amount", itoa64(amount))
}

// StartRace draws the seed once betting has closed. Returns it.
func StartRace(cur realm, n int) uint32 {
	who := caller(cur)
	r := raceOf(n)
	if time.Now().Before(r.OffAt) {
		panic("betting is still open")
	}
	if r.Started {
		panic("the race has started")
	}
	start(who, r)
	return r.Seed
}

// Whip cracks a whip over house's team. Bettors only, three a race, in the
// first WhipTime of the race. Returns the tick it lands on.
func Whip(cur realm, n, house int) int {
	who := caller(cur)
	checkHouse(house)
	r := raceOf(n)
	now := time.Now()
	if now.Before(r.OffAt) {
		panic("the race hasn't started")
	}
	if !r.Started {
		start(who, r)
	}
	if r.Settled || !now.Before(r.StartedAt.Add(WhipTime)) {
		panic("too late to whip")
	}
	t, ok := getTicket(r, who)
	if !ok {
		panic("bet on the race to hold a whip")
	}
	if t.Whips >= WhipsPerRun {
		panic("you have cracked your three whips")
	}
	if len(r.Whips) >= MaxWhips {
		panic("the whip rack is empty")
	}
	t.Whips++
	vael.Collect(cross(cur), who, whipCost)
	vael.AddToPot(cross(cur), whipCost)
	vael.CreditWhip(cross(cur), who, whipCost)
	tick := int(now.Sub(r.StartedAt)/(100*time.Millisecond)) + 1
	r.Whips = append(r.Whips, chariot.Whip{Tick: tick, House: house})
	note("whip", who, n, house, whipCost, tick)
	chain.Emit("Whip", "race", itoa(n), "player", who.String(), "house", itoa(house), "tick", itoa(tick))
	return tick
}

// Settle runs race n once its whip window has closed. Returns the winner.
func Settle(cur realm, n int) int {
	who := caller(cur)
	r := raceOf(n)
	if r.Settled {
		panic("the race is settled")
	}
	now := time.Now()
	if !r.Started {
		if now.Before(r.OffAt.Add(WhipTime)) {
			panic("the race is still running")
		}
		start(who, r)
	} else if now.Before(r.StartedAt.Add(WhipTime)) {
		panic("the race is still running")
	}
	r.Settled = true
	r.Result = chariot.Run(r.Seed, r.Laps, r.Whips)
	var total int64
	for _, p := range r.Pools {
		total += p
	}
	win := r.Result.Order[0]
	cut := total * TakeoutBps / 10_000
	toPot := cut
	if r.Pools[win] == 0 {
		toPot = total
	} else {
		r.Payout = total - cut
	}
	if toPot > 0 {
		held -= toPot
		vael.AddToPot(cross(cur), toPot)
	}
	chain.Emit("RaceSettled", "race", itoa(n), "seed", utoa(r.Seed), "winner", itoa(win),
		"order", orderStr(r.Result.Order), "ticks", itoa(r.Result.Ticks), "total", itoa64(total), "payout", itoa64(r.Payout))
	return win
}

// ClaimRace pays your winnings from a settled race.
func ClaimRace(cur realm, n int) int64 {
	who := caller(cur)
	r := raceOf(n)
	if !r.Settled {
		panic("the race isn't settled")
	}
	if r.Swept {
		panic("claims on that race are closed")
	}
	t, ok := getTicket(r, who)
	if !ok || t.Claimed {
		panic("nothing to claim")
	}
	amount := owed(r, t)
	if amount == 0 {
		panic("your team didn't win")
	}
	t.Claimed = true
	r.Claimed += amount
	held -= amount
	vael.Transfer(cross(cur), who, amount)
	note("claim", who, n, r.Result.Order[0], amount, 0)
	chain.Emit("RaceClaimed", "race", itoa(n), "player", who.String(), "amount", itoa64(amount))
	return amount
}

// SetCosts sets the whip cost and the least bet.
func SetCosts(cur realm, whip, bet int64) {
	owner.AssertOwnedBy(cur.Previous().Address())
	if whip < 1 || bet < 1 {
		panic("costs are at least 1")
	}
	whipCost, minBet = whip, bet
}

// ---------- Views ----------

// Solvency: the Gold this realm holds and what it owes (open pools, unclaimed
// winnings). Always equal.
func Solvency() (holds, owes int64) { return vael.BalanceOf(self), held }

// Count is how many races have been called.
func Count() int { return count }

// RaceJSON is race n: its state, pools, whips and (once settled) the result.
func RaceJSON(n int) string {
	if n < 0 || n >= count {
		return `{"n":` + itoa(n) + `,"exists":false}`
	}
	r := raceOf(n)
	var b strings.Builder
	b.WriteString(`{"n":` + itoa(n) + `,"exists":true,"laps":` + itoa(r.Laps) + `,"seed":` + utoa(r.Seed) +
		`,"started":` + btoa(r.Started) + `,"settled":` + btoa(r.Settled) + `,"swept":` + btoa(r.Swept) +
		`,"calledAt":` + itoa64(r.CalledAt.Unix()) + `,"offAt":` + itoa64(r.OffAt.Unix()) +
		`,"startedAtMs":` + itoa64(r.StartedAt.UnixMilli()) + `,"payout":` + itoa64(r.Payout) + `,"claimed":` + itoa64(r.Claimed) +
		`,"pools":[`)
	for h, p := range r.Pools {
		if h > 0 {
			b.WriteString(",")
		}
		b.WriteString(itoa64(p))
	}
	b.WriteString(`],"whips":[`)
	for i, w := range r.Whips {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(`[` + itoa(w.Tick) + `,` + itoa(w.House) + `]`)
	}
	b.WriteString(`]`)
	if r.Settled {
		b.WriteString(`,"order":[` + joinInts(r.Result.Order[:]) + `],"finishMs":[` + joinInts(r.Result.FinishMs[:]) +
			`],"lanes":[` + joinInts(r.Result.Lanes[:]) + `],"ticks":` + itoa(r.Result.Ticks))
	}
	b.WriteString("}")
	return b.String()
}

// TicketJSON is who's ticket in race n and what ClaimRace would pay now.
func TicketJSON(n int, who address) string {
	if n < 0 || n >= count {
		return `{"exists":false}`
	}
	r := raceOf(n)
	t, ok := getTicket(r, who)
	if !ok {
		return `{"exists":false}`
	}
	var o int64
	if r.Settled && !r.Swept && !t.Claimed {
		o = owed(r, t)
	}
	return `{"exists":true,"bets":[` + joinInts64(t.Bets[:]) + `],"whips":` + itoa(t.Whips) +
		`,"claimed":` + btoa(t.Claimed) + `,"owed":` + itoa64(o) + `}`
}

// ---------- Internals ----------

func caller(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("call this straight from your wallet")
	}
	return prev.Address()
}

func checkHouse(h int) {
	if h < 0 || h >= Houses {
		panic("there are eight houses, 0 to 7")
	}
}

func raceOf(n int) *Race {
	v := races.Get(pad(n))
	if v == nil {
		panic("no such race")
	}
	return v.(*Race)
}

func getTicket(r *Race, who address) (*Ticket, bool) {
	v := r.tickets.Get(who.String())
	if v == nil {
		return nil, false
	}
	return v.(*Ticket), true
}

func ticketOf(r *Race, who address) (*Ticket, bool) {
	if t, ok := getTicket(r, who); ok {
		return t, false
	}
	t := &Ticket{}
	r.tickets.Set(who.String(), t)
	return t, true
}

// start draws the seed from the running entropy, the race, the starter and
// the block's height and time (to the nanosecond).
func start(who address, r *Race) {
	now := time.Now()
	buf := string(pool[:]) + "|" + who.String() + "|race|" + itoa(r.N) + "|" +
		strconv.FormatInt(runtime.ChainHeight(), 10) + "|" + strconv.FormatInt(now.UnixNano(), 10)
	pool = sha256.Sum256([]byte(buf))
	r.Seed = uint32(pool[0])<<24 | uint32(pool[1])<<16 | uint32(pool[2])<<8 | uint32(pool[3])
	r.Started = true
	r.StartedAt = now
	chain.Emit("RaceStarted", "race", itoa(r.N), "seed", utoa(r.Seed))
}

func owed(r *Race, t *Ticket) int64 {
	win := r.Result.Order[0]
	if r.Pools[win] == 0 || t.Bets[win] == 0 {
		return 0
	}
	return r.Payout * t.Bets[win] / r.Pools[win]
}

// sweep closes race n: what its winners never claimed goes to the pot.
func sweep(cur realm, n int) {
	r := raceOf(n)
	if r.Swept {
		return
	}
	r.Swept = true
	left := r.Payout - r.Claimed
	if left > 0 {
		held -= left
		vael.AddToPot(cross(cur), left)
	}
	chain.Emit("RaceSwept", "race", itoa(n), "amount", itoa64(left))
}

func pad(n int) string {
	s := strconv.Itoa(n)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

func itoa(n int) string     { return strconv.Itoa(n) }
func itoa64(n int64) string { return strconv.FormatInt(n, 10) }
func utoa(n uint32) string  { return strconv.FormatUint(uint64(n), 10) }

func btoa(b bool) string {
	if b {
		return "true"
	}
	return "false"
}

func joinInts(xs []int) string {
	parts := make([]string, len(xs))
	for i, x := range xs {
		parts[i] = strconv.Itoa(x)
	}
	return strings.Join(parts, ",")
}

func joinInts64(xs []int64) string {
	parts := make([]string, len(xs))
	for i, x := range xs {
		parts[i] = strconv.FormatInt(x, 10)
	}
	return strings.Join(parts, ",")
}

func orderStr(o [Houses]int) string { return joinInts(o[:]) }
