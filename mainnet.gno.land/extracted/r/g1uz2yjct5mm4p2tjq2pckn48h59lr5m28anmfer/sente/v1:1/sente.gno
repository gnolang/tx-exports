// Package sente is a Go (baduk) club that lives in one realm: open challenges,
// correspondence games with every rule enforced on chain, an agreed scoring
// phase, move clocks, an Elo ladder and capture puzzles that answer back.
// Everything is played through gnoweb pages; see Render.
// Same path on gno.land mainnet (gnoland-1) and the onyx-1 testnet.
package sente

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"

	goban "gno.land/p/g1uz2yjct5mm4p2tjq2pckn48h59lr5m28anmfer/goban/v0"
)

type phase int

const (
	phaseOpen    phase = iota // waiting for an opponent
	phasePlay                 // stones are being played
	phaseScoring              // two passes: marking dead stones within one fixed window
	phaseOver
)

func (p phase) String() string {
	return [...]string{"open challenge", "in play", "scoring", "finished"}[p]
}

type game struct {
	id           int
	creator      address
	creatorColor goban.Color
	black, white address // set when the challenge is accepted
	g            *goban.Game
	moveHours    int
	moves        int // moves and passes played, capped at maxMoves
	phase        phase
	lastAction   int64 // unix seconds of the last move; in scoring, of the second pass
	dead         map[int]bool
	rev          int             // marks revision: raised on entering scoring and by every ToggleDead
	accepted     [3]bool         // per colour: accepted the current marks
	agreed       [3]map[int]bool // per colour: the marks that player last accepted
	result       string  // SGF style: "B+3.5", "W+R", "B+T", "0", "Cancelled"
	winner       goban.Color
}

type player struct {
	addr                address
	rating              int
	wins, losses, draws int
	solved              map[int]bool
}

var (
	games   = avl.NewTree() // key(id) -> *game
	players = avl.NewTree() // address -> *player
	nextID  = 1
	notice  string // curator's markdown on top of every page
	retired bool   // no new games; running games go on
)

const (
	maxKomi      = 21 // 10.5 points
	maxMoveHours = 24 * 30
	maxMoves     = 1000 // a capped game goes to scoring for good: bounds storage and page size
	startRating  = 1500
)

// OpenChallenge offers a game; anyone may accept it, including you (a practice
// game against yourself, unrated). color is "black" or "white" for your side.
func OpenChallenge(cur realm, size int, komiHalves int, color string, moveHours int) int {
	mustNotBeRetired()
	caller := cur.Previous().Address()
	g, err := goban.NewGame(size, komiHalves)
	if err != nil {
		panic(err.Error())
	}
	if komiHalves < 0 || komiHalves > maxKomi {
		panic("komi must be between 0 and 10.5 points (0 to 21 half points)")
	}
	if moveHours < 1 || moveHours > maxMoveHours {
		panic("moveHours must be between 1 and 720")
	}
	c := goban.Black
	switch strings.ToLower(strings.TrimSpace(color)) {
	case "black":
	case "white":
		c = goban.White
	default:
		panic(`color must be "black" or "white"`)
	}
	gm := &game{id: nextID, creator: caller, creatorColor: c, g: g, moveHours: moveHours, lastAction: now(), dead: map[int]bool{}}
	games.Set(key(gm.id), gm)
	nextID++
	return gm.id
}

// AcceptChallenge takes the open seat. Accepting your own challenge starts a
// practice game in which you play both colours.
func AcceptChallenge(cur realm, id int) {
	mustNotBeRetired()
	caller := cur.Previous().Address()
	gm := mustGame(id)
	if gm.phase != phaseOpen {
		panic("this challenge is no longer open")
	}
	if gm.creatorColor == goban.Black {
		gm.black, gm.white = gm.creator, caller
	} else {
		gm.black, gm.white = caller, gm.creator
	}
	getPlayer(gm.black)
	getPlayer(gm.white)
	gm.phase = phasePlay
	gm.lastAction = now()
}

// CancelChallenge withdraws your challenge before anyone accepts it.
func CancelChallenge(cur realm, id int) {
	gm := mustGame(id)
	if gm.creator != cur.Previous().Address() {
		panic("only the creator can cancel a challenge")
	}
	if gm.phase != phaseOpen {
		panic("only an open challenge can be cancelled")
	}
	gm.phase, gm.result = phaseOver, "Cancelled"
}

// Play places a stone at vertex ("D4") or passes ("pass"). Two passes in a
// row, or the 1,000th move, start the scoring phase.
func Play(cur realm, id int, vertex string) {
	gm := mustGame(id)
	if gm.phase != phasePlay {
		panic("the game is not in play (" + gm.phase.String() + ")")
	}
	gm.mustBeTurnOf(cur.Previous().Address())
	gm.mustBeInTime()
	x, y, pass, err := goban.ParseVertex(vertex, gm.g.Size())
	if err != nil {
		panic(err.Error())
	}
	if pass {
		gm.g.Pass()
	} else if _, err := gm.g.Play(x, y); err != nil {
		panic(err.Error())
	}
	gm.moves++
	if gm.g.ConsecutivePasses() >= 2 || gm.moves >= maxMoves {
		gm.phase = phaseScoring
		gm.rev++
		gm.dead = map[int]bool{}
		gm.accepted = [3]bool{}
		gm.agreed = [3]map[int]bool{}
	}
	gm.lastAction = now()
}

// Resign ends the game; the opponent wins. In a practice game the side to move resigns.
func Resign(cur realm, id int) {
	gm := mustGame(id)
	if gm.phase != phasePlay && gm.phase != phaseScoring {
		panic("the game is not running")
	}
	loser := gm.colorOf(cur.Previous().Address())
	if gm.practice() {
		loser = gm.g.ToMove()
	}
	gm.finish(loser.Opponent(), colorLetter(loser.Opponent())+"+R")
}

// ClaimTimeout ends a game whose clock ran out: in play, the side to move
// loses; in scoring, either player may finalise, and only the dead marks both
// players accepted count (none accepted: the board counts as it stands).
func ClaimTimeout(cur realm, id int) {
	gm := mustGame(id)
	caller := cur.Previous().Address()
	gm.colorOf(caller) // must be a player
	if gm.practice() {
		panic("practice games have no clock")
	}
	if now() <= gm.deadline() {
		panic("the clock has not run out yet")
	}
	switch gm.phase {
	case phasePlay:
		late := gm.g.ToMove()
		if gm.colorOf(caller) == late {
			panic("you cannot claim a timeout on your own move")
		}
		gm.finish(late.Opponent(), colorLetter(late.Opponent())+"+T")
	case phaseScoring:
		gm.dead = gm.agreedMarks()
		gm.finishByScore()
	default:
		panic("the game is not running")
	}
}

// ToggleDead marks or unmarks the whole group at vertex as dead. Any change
// clears both acceptances, so nobody is scored by surprise. Marking does not
// extend the scoring window.
func ToggleDead(cur realm, id int, vertex string) {
	gm := mustGame(id)
	if gm.phase != phaseScoring {
		panic("dead stones are marked only in the scoring phase")
	}
	gm.colorOf(cur.Previous().Address())
	gm.mustScoreInTime()
	x, y, pass, err := goban.ParseVertex(vertex, gm.g.Size())
	if err != nil || pass {
		panic("name a stone, such as D4")
	}
	stones := gm.g.Group(x, y)
	if stones == nil {
		panic("there is no stone at " + vertex)
	}
	n := gm.g.Size()
	mark := !gm.dead[stones[0][1]*n+stones[0][0]]
	for _, s := range stones {
		if mark {
			gm.dead[s[1]*n+s[0]] = true
		} else {
			delete(gm.dead, s[1]*n+s[0])
		}
	}
	gm.rev++
	gm.accepted = [3]bool{}
}

// AcceptScore agrees to the dead-stone marks of revision rev, the one shown on
// the game page; it fails if the marks changed since. When both players have
// agreed, the game ends with the area score.
func AcceptScore(cur realm, id int, rev int) {
	gm := mustGame(id)
	if gm.phase != phaseScoring {
		panic("there is nothing to accept: the game is not in scoring")
	}
	c := gm.colorOf(cur.Previous().Address())
	gm.mustScoreInTime()
	if rev != gm.rev {
		panic("the marks changed since revision " + strconv.Itoa(rev) + " (now " + strconv.Itoa(gm.rev) + "); check the board again")
	}
	if gm.practice() {
		gm.accepted[goban.Black], gm.accepted[goban.White] = true, true
	} else {
		gm.accepted[c] = true
	}
	marks := map[int]bool{}
	for p := range gm.dead {
		marks[p] = true
	}
	gm.agreed[c] = marks
	if gm.accepted[goban.Black] && gm.accepted[goban.White] {
		gm.finishByScore()
	}
}

// ResumePlay leaves the scoring phase and continues the game. Either player
// may resume inside the scoring window; the resumer's opponent then moves
// first, so a player can capture dead stones the other side refuses to accept.
func ResumePlay(cur realm, id int) {
	gm := mustGame(id)
	if gm.phase != phaseScoring {
		panic("the game is not in scoring")
	}
	c := gm.colorOf(cur.Previous().Address())
	gm.mustScoreInTime()
	handover := !gm.practice() && c == gm.g.ToMove() // the resumer must give the turn away
	if gm.moves >= maxMoves || (handover && gm.moves+1 >= maxMoves) {
		panic("the game reached the " + strconv.Itoa(maxMoves) + "-move cap; mark dead stones and accept the score")
	}
	gm.phase = phasePlay
	if handover { // recorded as the resumer's pass: goban colours moves by their place in the record
		gm.g.Pass()
		gm.moves++
	}
	gm.g.ResetPasses()
	gm.dead = map[int]bool{}
	gm.accepted = [3]bool{}
	gm.lastAction = now()
}

// SetNotice puts markdown text on top of every page ("" removes it), for
// example a link to a later version of the club. Curator only.
func SetNotice(cur realm, text string) {
	if cur.Previous().Address() != admin {
		panic("only the curator can set the notice")
	}
	notice = text
}

// SetRetired(true) stops new games (opening and accepting challenges); games
// already running go on to the end. Curator only.
func SetRetired(cur realm, on bool) {
	if cur.Previous().Address() != admin {
		panic("only the curator can retire the club")
	}
	retired = on
}

// PlayerCount, PlayerAt and PlayerStats read the ladder, so a later realm can
// import it. PlayerAt takes an index from 0 to PlayerCount()-1.
func PlayerCount() int { return players.Size() }

func PlayerAt(i int) address {
	k, _ := players.GetByIndex(i)
	return address(k)
}

func PlayerStats(a address) (rating, wins, losses, draws, solved int, ok bool) {
	p, ok := players.Get(a.String()).(*player)
	if !ok {
		return 0, 0, 0, 0, 0, false
	}
	return p.rating, p.wins, p.losses, p.draws, len(p.solved), true
}

// --- internals ---

func mustNotBeRetired() {
	if retired {
		panic("the club is retired: no new games")
	}
}

func now() int64 { return time.Now().Unix() }

func key(id int) string {
	s := strconv.Itoa(id)
	return strings.Repeat("0", 10-len(s)) + s
}

func mustGame(id int) *game {
	gm, ok := games.Get(key(id)).(*game)
	if !ok {
		panic("no game " + strconv.Itoa(id))
	}
	return gm
}

func getPlayer(a address) *player {
	if p, ok := players.Get(a.String()).(*player); ok {
		return p
	}
	p := &player{addr: a, rating: startRating, solved: map[int]bool{}}
	players.Set(a.String(), p)
	return p
}

func (gm *game) practice() bool { return gm.black == gm.white }

// rated: practice games and games lost on time before both sides moved do not count.
func (gm *game) rated() bool {
	return !gm.practice() && !(strings.HasSuffix(gm.result, "+T") && gm.moves < 2)
}

// colorOf returns the caller's colour and panics for outsiders.
func (gm *game) colorOf(a address) goban.Color {
	switch a {
	case gm.black:
		return goban.Black
	case gm.white:
		return goban.White
	}
	panic("you are not a player in this game")
}

func (gm *game) mustBeTurnOf(a address) {
	c := gm.colorOf(a)
	if !gm.practice() && c != gm.g.ToMove() {
		panic("it is not your turn")
	}
}

func (gm *game) deadline() int64 { return gm.lastAction + int64(gm.moveHours)*3600 }

func (gm *game) mustBeInTime() {
	if !gm.practice() && now() > gm.deadline() {
		panic("the clock ran out; the opponent may claim the game")
	}
}

// scoringClosed: the fixed window that opened at the second pass has passed.
func (gm *game) scoringClosed() bool {
	return gm.phase == phaseScoring && !gm.practice() && now() > gm.deadline()
}

func (gm *game) mustScoreInTime() {
	if gm.scoringClosed() {
		panic("the scoring window has closed; either player may finalise the score")
	}
}

// agreedMarks are the dead marks both players accepted.
func (gm *game) agreedMarks() map[int]bool {
	out := map[int]bool{}
	for p := range gm.agreed[goban.Black] {
		if gm.agreed[goban.White][p] {
			out[p] = true
		}
	}
	return out
}

// deadList lists the dead stones the score counts now: the current marks, or
// once the scoring window has closed, only the marks both players accepted.
func (gm *game) deadList() [][2]int {
	marks := gm.dead
	if gm.scoringClosed() {
		marks = gm.agreedMarks()
	}
	n := gm.g.Size()
	out := [][2]int{}
	for i := 0; i < n*n; i++ {
		if marks[i] {
			out = append(out, [2]int{i % n, i / n})
		}
	}
	return out
}

func (gm *game) finishByScore() {
	s := gm.g.AreaScore(gm.deadList())
	w := goban.Empty
	if s.Black > s.White {
		w = goban.Black
	} else if s.White > s.Black {
		w = goban.White
	}
	gm.finish(w, s.Result())
}

func (gm *game) finish(winner goban.Color, result string) {
	gm.phase, gm.winner, gm.result = phaseOver, winner, result
	if !gm.rated() {
		return
	}
	b, w := getPlayer(gm.black), getPlayer(gm.white)
	score := 500 // per mille for black: draw
	switch winner {
	case goban.Black:
		score = 1000
		b.wins++
		w.losses++
	case goban.White:
		score = 0
		w.wins++
		b.losses++
	default:
		b.draws++
		w.draws++
	}
	d := eloDelta(b.rating, w.rating, score)
	b.rating += d
	w.rating -= d
}

func colorLetter(c goban.Color) string {
	if c == goban.White {
		return "W"
	}
	return "B"
}
