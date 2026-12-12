// Package kiforahall hosts quick Go-family games on Gno.land, built on the
// same goban rules engine as the Kifora realm:
//
//   - Atari Duel: first capture wins. The classic way Go is taught to
//     beginners, and a game takes two minutes. Play a friend, or the
//     house bot, which answers inside your own transaction.
//   - Daily Hunt: single-player capture puzzles, checked on chain, with a
//     daily puzzle, a solve streak and a leaderboard.
package kiforahall

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1sxrhkjssta3hz5ulypy05vmcj44nk7a5fnm6wz/goban"
	"gno.land/p/nt/avl/v0"
)

// ---------------- Atari Duel ----------------

const (
	DuelOpen     = "open"
	DuelActive   = "active"
	DuelFinished = "finished"
	duelSize     = 9
	idleLimit    = 24 * time.Hour
)

type Duel struct {
	ID         int
	Black      address // creator, moves first
	White      address
	Game       *goban.Game
	Status     string
	Winner     address
	Reason     string // "capture", "resign", "timeout"
	CreatedAt  time.Time
	LastMoveAt time.Time
	Bot        bool // white is the realm's bot
}

var (
	duels    avl.Tree // id key -> *Duel
	nextDuel = 1
	duelWins avl.Tree // address -> int (wins against people)
	botWins  avl.Tree // address -> int (wins against the bot)
	botAddr  address
)

func key(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 8 {
		s = "0" + s
	}
	return s
}

func mustDuel(id int) *Duel {
	v := duels.Get(key(id))
	if v == nil {
		panic("kifora: no duel with id " + strconv.Itoa(id))
	}
	return v.(*Duel)
}

func check(err error) {
	if err != nil {
		panic(err.Error())
	}
}

// OpenDuel opens a 9x9 Atari Duel. You play black and move first once
// someone joins. Returns the duel id.
func OpenDuel(cur realm) int {
	d := &Duel{ID: nextDuel, Black: cur.Previous().Address(), Status: DuelOpen, CreatedAt: time.Now()}
	duels.Set(key(d.ID), d)
	nextDuel++
	return d.ID
}

// JoinDuel takes the white seat of an open duel; the game starts at once.
func JoinDuel(cur realm, id int) {
	d := mustDuel(id)
	caller := cur.Previous().Address()
	if d.Status != DuelOpen {
		panic("kifora: duel is not open")
	}
	if caller == d.Black {
		panic("kifora: you cannot join your own duel")
	}
	d.White = caller
	d.Game = goban.NewGame(duelSize, 1)
	d.Status = DuelActive
	d.LastMoveAt = time.Now()
}

// CancelDuel withdraws a duel nobody has joined yet.
func CancelDuel(cur realm, id int) {
	d := mustDuel(id)
	if d.Status != DuelOpen || cur.Previous().Address() != d.Black {
		panic("kifora: only the creator can cancel an open duel")
	}
	duels.Remove(key(id))
}

func seat(d *Duel, a address) goban.Color {
	if a == d.Black {
		return goban.Black
	}
	if a == d.White {
		return goban.White
	}
	return goban.Empty
}

func activeSeat(cur realm, id int) (*Duel, goban.Color, address) {
	d := mustDuel(id)
	if d.Status != DuelActive {
		panic("kifora: duel is not active")
	}
	a := cur.Previous().Address()
	c := seat(d, a)
	if c == goban.Empty {
		panic("kifora: you are not playing in this duel")
	}
	return d, c, a
}

func finishDuel(d *Duel, winner address, reason string) {
	d.Status = DuelFinished
	d.Winner = winner
	d.Reason = reason
	board := &duelWins
	if d.Bot {
		if winner == d.White {
			return // the bot keeps no trophies
		}
		board = &botWins
	}
	n := 0
	if v := board.Get(winner.String()); v != nil {
		n = v.(int)
	}
	board.Set(winner.String(), n+1)
}

// BotDuel starts a duel against the house bot. You play black; the bot
// answers inside the same transaction as each of your moves.
func BotDuel(cur realm) int {
	botAddr = cur.Address()
	now := time.Now()
	d := &Duel{ID: nextDuel, Black: cur.Previous().Address(), White: botAddr, Status: DuelActive, Bot: true,
		Game: goban.NewGame(duelSize, 1), CreatedAt: now, LastMoveAt: now}
	duels.Set(key(d.ID), d)
	nextDuel++
	return d.ID
}

// DuelMove plays a stone, e.g. "E5". The first capture wins the duel.
// Suicide and ko are illegal, as in Go; there is no passing.
func DuelMove(cur realm, id int, point string) {
	d, c, a := activeSeat(cur, id)
	x, y, err := d.Game.Board.ParseCoord(point)
	check(err)
	captured, err := d.Game.Play(c, x, y)
	check(err)
	d.LastMoveAt = time.Now()
	if captured > 0 {
		finishDuel(d, a, "capture")
		return
	}
	if d.Bot {
		botMove(d)
	}
}

func abs(v int) int {
	if v < 0 {
		return -v
	}
	return v
}

// botMove picks white's reply with simple, readable priorities: capture
// if possible, rescue own stones in atari, put black in atari, never walk
// into atari, stay near the action. Ties are broken deterministically.
func botMove(d *Duel) {
	g := d.Game
	b := g.Board
	n := b.Size
	me, opp := goban.White, goban.Black
	lx, ly := n/2, n/2
	if mv, ok := g.LastMove(); ok && !mv.Pass {
		lx, ly = mv.X, mv.Y
	}
	type cand struct{ x, y, score int }
	var cands []cand
	dirs := [4][2]int{{1, 0}, {-1, 0}, {0, 1}, {0, -1}}
	for y := 0; y < n; y++ {
		for x := 0; x < n; x++ {
			if b.At(x, y) != goban.Empty {
				continue
			}
			c := b.Clone()
			captured, err := c.Place(x, y, me)
			if err != nil {
				continue
			}
			libs := c.Liberties(x, y)
			score := libs * 15
			if captured > 0 {
				score += 100000 + captured*100
			}
			if libs == 1 && captured == 0 {
				score -= 20000 // self-atari loses on the spot
			}
			for _, dv := range dirs {
				nx, ny := x+dv[0], y+dv[1]
				if !b.InBounds(nx, ny) {
					continue
				}
				switch b.At(nx, ny) {
				case me:
					if b.Liberties(nx, ny) == 1 && libs > 1 {
						score += 30000 + libs*50 // rescue
					}
				case opp:
					if c.At(nx, ny) == opp {
						switch c.Liberties(nx, ny) {
						case 1:
							score += 900
						case 2:
							score += 140
						}
					}
				}
			}
			score -= (abs(x-lx) + abs(y-ly)) * 6
			if x == 0 || y == 0 || x == n-1 || y == n-1 {
				score -= 40
			}
			score += int((uint32(x*31+y*17+len(g.Moves)*13) * 2654435761) >> 27)
			cands = append(cands, cand{x, y, score})
		}
	}
	for len(cands) > 0 {
		bi := 0
		for i := range cands {
			if cands[i].score > cands[bi].score {
				bi = i
			}
		}
		pick := cands[bi]
		cands = append(cands[:bi], cands[bi+1:]...)
		captured, err := g.Play(me, pick.x, pick.y)
		if err != nil {
			continue // ko or other rule; try the next idea
		}
		if captured > 0 {
			finishDuel(d, d.White, "capture")
		}
		return
	}
	finishDuel(d, d.Black, "resign") // no legal move left
}

// ResignDuel concedes the duel.
func ResignDuel(cur realm, id int) {
	d, c, _ := activeSeat(cur, id)
	if c == goban.Black {
		finishDuel(d, d.White, "resign")
	} else {
		finishDuel(d, d.Black, "resign")
	}
}

// ClaimIdle wins a duel whose opponent has not moved for 24 hours.
func ClaimIdle(cur realm, id int) {
	d, c, a := activeSeat(cur, id)
	if d.Bot {
		panic("kifora: the bot never keeps you waiting")
	}
	if d.Game.ToMove == c {
		panic("kifora: it is your move")
	}
	if time.Since(d.LastMoveAt) < idleLimit {
		panic("kifora: your opponent still has time")
	}
	finishDuel(d, a, "timeout")
}

// ---------------- Daily Hunt (capture puzzles) ----------------

// Puzzle: Black to play. The answer is the move that captures the most
// white stones; tests prove it is the unique best move on every board.
type Puzzle struct {
	Title  string
	Prompt string
	Rows   [duelSize]string
	Answer string
}

// Answers are public — this realm is open source, like everything on
// chain. The puzzles are for practice and fun, not for prizes.
var puzzles = []Puzzle{
	{"Corner squeeze", "One white stone is short of breath in the corner. Take it.", [9]string{
		"wb.......", ".........", ".........", ".........", ".........", ".........", ".........", ".........", "........."}, "A8"},
	{"Edge pair", "Two white stones hug the first line. Finish them.", [9]string{
		".........", ".........", ".........", ".........", ".........", ".........", ".........", "...b.....", "..bwwb..."}, "E2"},
	{"Pillar", "A white column in the centre has one way out. Close it.", [9]string{
		".........", ".......w.", "....b.bw.", "...bwb...", "...bwb...", ".........", ".........", ".........", "........."}, "E4"},
	{"Bigger prize", "Two white groups are in atari. Take the one worth more.", [9]string{
		".bbb.....", "bwwwb....", ".bb......", ".........", ".........", ".........", ".........", "......bwb", ".......b."}, "D7"},
	{"Left edge", "Capture the white stones on the left edge — don't be distracted.", [9]string{
		".........", ".........", ".........", ".........", ".........", "....bwb..", ".........", "wb.......", "wb......."}, "A3"},
	{"The T", "A white T-shape in the centre. Find its last liberty.", [9]string{
		"wb.......", ".........", ".........", "...bbb...", "..bwwwb..", "...bwb...", ".........", ".........", "........."}, "E3"},
	{"Big corner", "Five white stones in the corner, two in the other. Choose well.", [9]string{
		"wwwb.....", "ww.......", "bb.......", ".........", ".........", ".........", ".......bb", "......bww", ".......b."}, "C8"},
}

// PuzzleBoard builds the starting position of puzzle n (1-based).
func PuzzleBoard(n int) *goban.Board {
	p := puzzles[n-1]
	b := goban.NewBoard(duelSize)
	for y, row := range p.Rows {
		for x := 0; x < duelSize; x++ {
			switch row[x] {
			case 'b':
				b.Points[y*duelSize+x] = goban.Black
			case 'w':
				b.Points[y*duelSize+x] = goban.White
			}
		}
	}
	return b
}

type Hunter struct {
	Addr      address
	Solved    []int // puzzle numbers solved
	Attempts  int
	Streak    int // consecutive days the daily puzzle was solved
	LastDaily int64
}

var hunters avl.Tree // address -> *Hunter

func today() int64 { return time.Now().Unix() / 86400 }

// DailyPuzzle returns today's puzzle number (1-based).
func DailyPuzzle() int { return int(today()%int64(len(puzzles))) + 1 }

func hunter(a address) *Hunter {
	if v := hunters.Get(a.String()); v != nil {
		return v.(*Hunter)
	}
	h := &Hunter{Addr: a}
	hunters.Set(a.String(), h)
	return h
}

func (h *Hunter) has(n int) bool {
	for _, s := range h.Solved {
		if s == n {
			return true
		}
	}
	return false
}

// Solve submits an answer to puzzle n, e.g. Solve(3, "E4"). Returns true
// when correct. Wrong answers are counted but never revert.
func Solve(cur realm, n int, point string) bool {
	if n < 1 || n > len(puzzles) {
		panic("kifora: no puzzle " + strconv.Itoa(n))
	}
	h := hunter(cur.Previous().Address())
	h.Attempts++
	b := PuzzleBoard(n)
	x, y, err := b.ParseCoord(point)
	if err != nil {
		return false
	}
	ax, ay, _ := b.ParseCoord(puzzles[n-1].Answer)
	if x != ax || y != ay {
		return false
	}
	if !h.has(n) {
		h.Solved = append(h.Solved, n)
	}
	if n == DailyPuzzle() {
		d := today()
		if h.LastDaily == d-1 {
			h.Streak++
		} else if h.LastDaily != d {
			h.Streak = 1
		}
		h.LastDaily = d
	}
	return true
}

// ---------------- helpers for Render ----------------

func strip(s string) string { return strings.TrimSpace(s) }
