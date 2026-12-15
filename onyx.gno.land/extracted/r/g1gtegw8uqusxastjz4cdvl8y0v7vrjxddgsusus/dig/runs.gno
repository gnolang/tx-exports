package dig

import (
	"chain"
	"chain/runtime"
	"encoding/hex"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/g1gtegw8uqusxastjz4cdvl8y0v7vrjxddgsusus/minefield"
)

// Run is one ranked try: the Challenge of the Day, or one side of a race.
type Run struct {
	Player       address
	Date         string
	Portal       int
	Scope        string // whose board: the player's address, or "race:<id>"
	Session      string // hex ed25519 key that signs this run's taps to the server
	Started      time.Time
	StartHeight  int64
	Finished     time.Time
	FinishHeight int64
	Moves        string
	Submitted    bool
	Verified     bool
	Status       string // after replay: won, lost, playing (gave up)
	Seconds      int64  // finish - start, by block time
	Seq          int    // start order, breaks ties
}

var (
	runs   = avl.NewTree() // date + "/" + address -> *Run (Challenge of the Day)
	runSeq = 0

	// SHARD prizes for 1st, 2nd and 3rd.
	Prizes = []int64{10, 4, 2}
)

func runKey(date string, a address) string { return date + "/" + a.String() }

func getRun(date string, a address) *Run {
	v := runs.Get(runKey(date, a))
	if v == nil {
		return nil
	}
	return v.(*Run)
}

// openDay returns today's day, checking that play is open.
func openDay() *Day {
	d := mustDay(today())
	if d.Random == "" {
		panic("today's board is not open yet")
	}
	return d
}

func newRun(player address, d *Day, portal int, scope, session string) *Run {
	mustHex32(session, "session key")
	runSeq++
	return &Run{
		Player:      player,
		Date:        d.Date,
		Portal:      portal,
		Scope:       scope,
		Session:     session,
		Started:     now(),
		StartHeight: runtime.ChainHeight(),
		Seq:         runSeq,
	}
}

// LogMessage is what the operator signs to confirm a move log is the one
// that was played against its answers. It stops a player from trying a branch
// of moves after seeing a mine.
func LogMessage(date string, portal int, scope string, player address, moves string) string {
	return "dig-log|v1|" + date + "|" + strconv.Itoa(portal) + "|" + scope + "|" + player.String() + "|" + moves
}

var skipLogSig = false // tests only

func checkLog(r *Run, moves, sigHex string) {
	if skipLogSig {
		return
	}
	pub, err1 := hex.DecodeString(operatorPubKey)
	sig, err2 := hex.DecodeString(sigHex)
	if err1 != nil || err2 != nil || !verifySig(pub, []byte(LogMessage(r.Date, r.Portal, r.Scope, r.Player, moves)), sig) {
		panic("the move log is not signed by the operator")
	}
}

func submit(r *Run, moves, logSig string) {
	if r.Submitted {
		panic("this run is already in")
	}
	if !now().Before(dayEnd(r.Date)) {
		panic("the day is over")
	}
	if _, err := minefield.ParseMoves(moves); err != nil {
		panic(err.Error())
	}
	checkLog(r, moves, logSig)
	r.Moves = moves
	r.Finished = now()
	r.FinishHeight = runtime.ChainHeight()
	r.Seconds = int64(r.Finished.Sub(r.Started) / time.Second)
	r.Submitted = true
}

// verify replays a run once the secret is out.
func verify(d *Day, r *Run) {
	if r.Verified {
		return
	}
	if !r.Submitted {
		r.Status = minefield.Playing
		r.Verified = true
		return
	}
	ms, err := minefield.ParseMoves(r.Moves)
	if err != nil {
		r.Status = minefield.Lost
	} else {
		r.Status = minefield.Replay(boardFor(d, r.Portal, r.Scope), ms).Status
	}
	r.Verified = true
}

// StartRun starts your one ranked try at today's Challenge of the Day. Your
// clock starts at this block. Every wallet gets its own layout of the Portal.
// session is a throwaway ed25519 public key (hex) the browser makes; it signs
// each tap to the answer server so nobody else can play your board.
func StartRun(cur realm, session string) {
	player := cur.Previous().Address()
	d := openDay()
	if getRun(d.Date, player) != nil {
		panic("you already started today's challenge")
	}
	r := newRun(player, d, d.Portal, player.String(), session)
	runs.Set(runKey(d.Date, player), r)
	d.Runs = append(d.Runs, player.String())
	chain.Emit("RunStarted", "date", d.Date, "player", player.String(), "portal", strconv.Itoa(d.Portal))
}

// SubmitRun sends your move log ("r12,f30,c44") with the operator's
// signature on it. Your clock stops here.
func SubmitRun(cur realm, moves, logSig string) {
	player := cur.Previous().Address()
	r := getRun(today(), player)
	if r == nil {
		panic("start a run first")
	}
	submit(r, moves, logSig)
	chain.Emit("RunSubmitted", "date", r.Date, "player", player.String(), "seconds", strconv.FormatInt(r.Seconds, 10))
}

// VerifyRun replays one player's run after the reveal. Anyone can call it.
func VerifyRun(cur realm, date string, player address) string {
	d := mustDay(date)
	r := getRun(date, player)
	if r == nil {
		panic("no run")
	}
	verify(d, r)
	return r.Status
}

func runLess(a, b *Run) bool {
	if a.Seconds != b.Seconds {
		return a.Seconds < b.Seconds
	}
	if a.FinishHeight != b.FinishHeight {
		return a.FinishHeight < b.FinishHeight
	}
	return a.Seq < b.Seq
}

// Leaderboard returns the day's verified clears, fastest first.
func leaderboard(date string) []*Run {
	d := getDay(date)
	out := []*Run{}
	if d == nil {
		return out
	}
	for _, a := range d.Runs {
		r := getRun(date, address(a))
		if r != nil && r.Verified && r.Status == minefield.Won {
			out = append(out, r)
		}
	}
	// insertion sort: few runs per day
	for i := 1; i < len(out); i++ {
		for j := i; j > 0 && runLess(out[j], out[j-1]); j-- {
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	return out
}

// verifyBatch is how many runs one AwardDay call replays.
const verifyBatch = 8

// AwardDay replays every run of a revealed day and pays SHARD to the three
// fastest clears. The operator can call it as soon as the day is revealed;
// anyone can after six more hours.
func AwardDay(cur realm, date string) bool {
	d := mustDay(date)
	if d.Secret == "" {
		panic("the day is not revealed yet")
	}
	if d.Awarded {
		panic("already awarded")
	}
	caller := cur.Previous().Address()
	if caller != operator && caller != owner && now().Before(d.RevealedAt.Add(6*time.Hour)) {
		panic("only the operator can award in the first six hours after the reveal")
	}
	// Replay in batches so one call stays within the gas limit. Call again
	// until it pays out.
	done := 0
	for _, a := range d.Runs {
		r := getRun(date, address(a))
		if r.Verified {
			continue
		}
		if done == verifyBatch {
			chain.Emit("AwardPending", "date", date)
			return false
		}
		verify(d, r)
		done++
	}
	board := leaderboard(date)
	for i := 0; i < len(board) && i < len(Prizes); i++ {
		mintShard(board[i].Player, Prizes[i])
		chain.Emit("ShardAwarded", "date", date, "place", strconv.Itoa(i+1), "player", board[i].Player.String(), "amount", strconv.FormatInt(Prizes[i], 10))
	}
	d.Awarded = true
	return true
}
