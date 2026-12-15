package dig

import (
	"chain"
	"chain/runtime"
	"strconv"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/g1gtegw8uqusxastjz4cdvl8y0v7vrjxddgsusus/minefield"
)

// A race: two players stake the same GNOT on the same hidden board. After the
// reveal the realm replays both move logs. A clear beats no clear, then the
// faster clear wins. Draws and unjoined races refund. Viewers can back either
// player; the winner's backers split the backing pot minus a 5% cut.

const (
	RaceOpen    = "open"    // waiting for an opponent
	RaceReady   = "ready"   // both in, nobody has started
	RaceLive    = "live"    // at least one player started
	RaceSettled = "settled" // paid out
)

type Back struct {
	Backer address
	Side   int // 0 creator, 1 opponent
	Amount int64
}

type Race struct {
	ID      int
	Date    string
	Portal  int
	Stake   int64 // ugnot each
	Players [2]address
	Runs    [2]*Run
	State   string
	Winner  int // -1 draw or none
	Backs   []Back
	BackPot [2]int64
	Cut     int64
	Result  string
}

var (
	races  = avl.NewTree() // id -> *Race
	raceID = 0

	MaxStake int64 = 10_000_000 // 10 GNOT
	MaxBack  int64 = 5_000_000  // 5 GNOT per backer per race
	CutBps   int64 = 500        // 5%
)

func getRace(id int) *Race {
	v := races.Get(strconv.Itoa(id))
	if v == nil {
		panic("no such race")
	}
	return v.(*Race)
}

func GetRaceState(id int) string { return getRace(id).State }

func SetLimits(cur realm, maxStake, maxBack, cutBps int64) {
	assertOwner(cur)
	if maxStake < 0 || maxBack < 0 || cutBps < 0 || cutBps > 1000 {
		panic("bad limits")
	}
	MaxStake, MaxBack, CutBps = maxStake, maxBack, cutBps
}

func raceScope(id int) string { return "race:" + strconv.Itoa(id) }

// CreateRace opens a race on a Portal for today. Send your stake in ugnot
// (0 for a friendly race).
func CreateRace(cur realm, portal int) int {
	runtime.AssertOriginCall()
	player := cur.Previous().Address()
	d := openDay()
	traitsOf(portal) // checks the range
	stake := paid()
	if stake > MaxStake {
		panic("stake is above the limit")
	}
	raceID++
	r := &Race{ID: raceID, Date: d.Date, Portal: portal, Stake: stake, State: RaceOpen, Winner: -1}
	r.Players[0] = player
	races.Set(strconv.Itoa(r.ID), r)
	chain.Emit("RaceCreated", "id", strconv.Itoa(r.ID), "player", player.String(), "stake", strconv.FormatInt(stake, 10))
	return r.ID
}

// JoinRace joins an open race. Send the same stake.
func JoinRace(cur realm, id int) {
	runtime.AssertOriginCall()
	player := cur.Previous().Address()
	r := getRace(id)
	if r.State != RaceOpen {
		panic("this race is not open")
	}
	if r.Date != today() {
		panic("this race was for another day")
	}
	if player == r.Players[0] {
		panic("you cannot race yourself")
	}
	if paid() != r.Stake {
		panic("send exactly " + strconv.FormatInt(r.Stake, 10) + " ugnot")
	}
	r.Players[1] = player
	r.State = RaceReady
	chain.Emit("RaceJoined", "id", strconv.Itoa(id), "player", player.String())
}

func side(r *Race, a address) int {
	if r.Players[0] == a {
		return 0
	}
	if r.Players[1] == a && r.Players[1] != "" {
		return 1
	}
	return -1
}

// StartRace starts your clock on a race board.
func StartRace(cur realm, id int, session string) {
	player := cur.Previous().Address()
	r := getRace(id)
	s := side(r, player)
	if s < 0 {
		panic("you are not in this race")
	}
	if r.State != RaceReady && r.State != RaceLive {
		panic("the race is not ready")
	}
	if r.Runs[s] != nil {
		panic("you already started")
	}
	d := mustDay(r.Date)
	if r.Date != today() || d.Random == "" {
		panic("this race was for another day")
	}
	r.Runs[s] = newRun(player, d, r.Portal, raceScope(id), session)
	r.State = RaceLive
	chain.Emit("RaceStarted", "id", strconv.Itoa(id), "player", player.String())
}

// SubmitRace sends your move log for a race.
func SubmitRace(cur realm, id int, moves, logSig string) {
	player := cur.Previous().Address()
	r := getRace(id)
	s := side(r, player)
	if s < 0 || r.Runs[s] == nil {
		panic("start the race first")
	}
	submit(r.Runs[s], moves, logSig)
	chain.Emit("RaceSubmitted", "id", strconv.Itoa(id), "player", player.String(), "seconds", strconv.FormatInt(r.Runs[s].Seconds, 10))
}

// BackPlayer puts GNOT on one side of a race (0 = creator, 1 = opponent).
// Backing closes once either player starts. Racers cannot back.
func BackPlayer(cur realm, id int, sideIdx int) {
	runtime.AssertOriginCall()
	backer := cur.Previous().Address()
	r := getRace(id)
	if r.State != RaceReady {
		panic("backing is closed")
	}
	if sideIdx != 0 && sideIdx != 1 {
		panic("side must be 0 or 1")
	}
	if side(r, backer) >= 0 {
		panic("racers cannot back")
	}
	amt := paid()
	if amt <= 0 {
		panic("send some ugnot")
	}
	total := amt
	for _, b := range r.Backs {
		if b.Backer == backer {
			total += b.Amount
		}
	}
	if total > MaxBack {
		panic("backing is above the limit")
	}
	r.Backs = append(r.Backs, Back{Backer: backer, Side: sideIdx, Amount: amt})
	r.BackPot[sideIdx] += amt
	chain.Emit("PlayerBacked", "id", strconv.Itoa(id), "backer", backer.String(), "side", strconv.Itoa(sideIdx), "amount", strconv.FormatInt(amt, 10))
}

// winnerOf compares two replayed runs: -1 draw.
func winnerOf(a, b *Run) int {
	aw := a != nil && a.Status == minefield.Won
	bw := b != nil && b.Status == minefield.Won
	if aw && !bw {
		return 0
	}
	if bw && !aw {
		return 1
	}
	if !aw && !bw {
		return -1
	}
	if a.Seconds < b.Seconds {
		return 0
	}
	if b.Seconds < a.Seconds {
		return 1
	}
	return -1
}

// SettleRace pays a race after its day is revealed. Anyone can call it.
func SettleRace(cur realm, id int) {
	r := getRace(id)
	if r.State == RaceSettled {
		panic("already settled")
	}
	d := mustDay(r.Date)
	if r.State == RaceOpen {
		// Nobody joined: refund once the day is over.
		if now().Before(dayEnd(r.Date)) {
			panic("the race can still be joined today")
		}
		pay(cur, r.Players[0], r.Stake)
		r.State, r.Result = RaceSettled, "nobody joined, stake refunded"
		chain.Emit("RaceSettled", "id", strconv.Itoa(id), "result", "refund")
		return
	}
	if d.Secret == "" {
		panic("the day is not revealed yet")
	}
	for s := 0; s < 2; s++ {
		if r.Runs[s] != nil {
			verify(d, r.Runs[s])
		}
	}
	r.Winner = winnerOf(r.Runs[0], r.Runs[1])
	if r.Winner < 0 {
		pay(cur, r.Players[0], r.Stake)
		pay(cur, r.Players[1], r.Stake)
		r.Result = "draw, stakes refunded"
	} else {
		pay(cur, r.Players[r.Winner], 2*r.Stake)
		r.Result = "won by side " + strconv.Itoa(r.Winner)
	}
	settleBacks(cur, r)
	r.State = RaceSettled
	chain.Emit("RaceSettled", "id", strconv.Itoa(id), "winner", strconv.Itoa(r.Winner))
}

// settleBacks splits the backing pot. Refunds take no cut.
func settleBacks(cur realm, r *Race) {
	pot := r.BackPot[0] + r.BackPot[1]
	if pot == 0 {
		return
	}
	if r.Winner < 0 || r.BackPot[r.Winner] == 0 {
		for _, b := range r.Backs {
			pay(cur, b.Backer, b.Amount)
		}
		return
	}
	r.Cut = pot * CutBps / 10000
	share := pot - r.Cut
	winPot := r.BackPot[r.Winner]
	var given int64
	last := -1
	for i, b := range r.Backs {
		if b.Side == r.Winner {
			last = i
		}
	}
	for i, b := range r.Backs {
		if b.Side != r.Winner {
			continue
		}
		amt := share * b.Amount / winPot
		if i == last {
			amt = share - given // rounding dust goes to the last winner
		}
		given += amt
		pay(cur, b.Backer, amt)
	}
	pay(cur, treasury, r.Cut)
}
