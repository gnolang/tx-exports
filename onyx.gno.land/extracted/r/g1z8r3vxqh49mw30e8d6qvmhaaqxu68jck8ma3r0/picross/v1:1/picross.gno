// Package picross is Tavern Picross: a daily nonogram (picross) puzzle that
// lives entirely on-chain.
//
// Every UTC day a new puzzle appears. Players solve it off-chain (in their
// head, on paper, or with the free "check" preview page) and submit the grid
// with Submit. The realm verifies the grid against the row and column clues,
// then records the solve: rank of the day, points, streaks and leaderboards.
//
// No coins are handled by this realm.
package picross

// submission revision 2: re-submitted so the onyx approval oracle re-verifies it.

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

const (
	secondsPerDay = 86400
	minSide       = 5
	maxSide       = 20

	basePoints   = 10
	maxStreakBon = 5
)

// rankBonus is the extra score for the first three solvers of the day.
var rankBonus = []int{5, 3, 1}

// Puzzle is a nonogram defined only by its clues.
type Puzzle struct {
	ID       int
	Title    string
	Emoji    string
	W, H     int
	RowClues string // canonical row clues, top to bottom, e.g. "0;7;1 1 1 1"
	ColClues string // canonical column clues, left to right
}

// Solve is one accepted submission.
type Solve struct {
	Player address
	Rank   int   // 1 = first solver of the day
	Points int   // points awarded for this solve
	Height int64 // block height of the solving tx
	Time   int64 // block time (unix seconds)
}

// Day holds the record of one puzzle day. It is created on the first solve,
// which also pins the day's puzzle forever.
type Day struct {
	N        int
	PuzzleID int
	Solves   []*Solve
	Picture  string // first accepted grid, revealed once the day is over
}

// Player is the all-time record of one address.
type Player struct {
	Addr       address
	Solves     int
	Points     int
	Firsts     int // number of days this player solved first
	Streak     int // current streak of consecutive days
	BestStreak int
	LastDay    int // last day solved, -1 if never
	BestRank   int
}

var (
	admin   address = "g1z8r3vxqh49mw30e8d6qvmhaaqxu68jck8ma3r0"
	puzzles []*Puzzle
	days    = avl.NewTree() // dayKey(n) -> *Day
	players = avl.NewTree() // address string -> *Player

	epochDay    int64 // unix day of day #0 (the deploy day)
	totalSolves int
)

func init() {
	epochDay = time.Now().Unix() / secondsPerDay
	for _, s := range seedPuzzles() {
		if _, err := addPuzzle(s.title, s.emoji, s.rows, s.cols); err != nil {
			panic("bad seed puzzle " + s.title + ": " + err.Error())
		}
	}
}

// ---------------------------------------------------------------------------
// Public (crossing) functions

// Submit submits your solution for today's puzzle.
//
// The solution is the grid, row by row, top to bottom: "x" (or "#", "1") for
// a filled cell and "." (or "0", "-", "_") for an empty one. Rows may be
// separated with "/", "," or spaces, e.g. "..xx..xx../.xxxxxxxx./...".
// A wrong grid makes the transaction fail with a hint about the first
// mismatching row or column; a correct one returns your rank and points.
func Submit(cur realm, solution string) string {
	caller := cur.Previous().Address()
	s := submit(caller, today(), solution, runtime.ChainHeight(), time.Now().Unix())
	chain.Emit("Solved",
		"player", caller.String(),
		"day", strconv.Itoa(s.dayN),
		"rank", strconv.Itoa(s.solve.Rank),
		"points", strconv.Itoa(s.solve.Points),
	)
	return ufmtSolved(s)
}

// AddPuzzle appends a puzzle to the rotation (admin only). Returns its ID.
func AddPuzzle(cur realm, title, emoji, rowClues, colClues string) int {
	assertAdmin(cur.Previous().Address())
	id, err := addPuzzle(title, emoji, rowClues, colClues)
	if err != nil {
		panic(err.Error())
	}
	chain.Emit("PuzzleAdded", "id", strconv.Itoa(id), "title", title)
	return id
}

// SetAdmin hands the admin role to another address (admin only).
func SetAdmin(cur realm, newAdmin address) {
	assertAdmin(cur.Previous().Address())
	if !newAdmin.IsValid() {
		panic("invalid address")
	}
	admin = newAdmin
}

// ---------------------------------------------------------------------------
// Read-only helpers (free to query with vm/qeval)

// Check verifies a grid against today's puzzle without recording anything.
func Check(solution string) string {
	p := PuzzleForDay(today())
	grid, err := parseGrid(solution, p.W, p.H)
	if err != nil {
		return "invalid grid: " + err.Error()
	}
	if err := p.Verify(grid); err != nil {
		return "not yet: " + err.Error()
	}
	return "correct! submit it with Submit"
}

// Today returns today's day number (0 = deploy day).
func Today() int { return today() }

// Admin returns the current admin address.
func Admin() address { return admin }

// PuzzleCount returns the number of puzzles in the rotation.
func PuzzleCount() int { return len(puzzles) }

// PuzzleForDay returns the puzzle of day n. A day that already has solves
// keeps its pinned puzzle; other days follow the rotation.
func PuzzleForDay(n int) *Puzzle {
	if d := getDay(n); d != nil {
		return puzzles[d.PuzzleID]
	}
	return puzzles[n%len(puzzles)]
}

// ---------------------------------------------------------------------------
// Core logic

type submitResult struct {
	dayN   int
	puzzle *Puzzle
	solve  *Solve
	player *Player
}

func submit(caller address, n int, solution string, height, now int64) submitResult {
	p := PuzzleForDay(n)
	grid, err := parseGrid(solution, p.W, p.H)
	if err != nil {
		panic("invalid grid: " + err.Error())
	}
	if err := p.Verify(grid); err != nil {
		panic("wrong solution: " + err.Error())
	}

	d := getDay(n)
	if d == nil {
		d = &Day{N: n, PuzzleID: p.ID, Picture: encodeGrid(grid, p.W)}
		days.Set(dayKey(n), d)
	}
	for _, s := range d.Solves {
		if s.Player == caller {
			panic("you already solved day #" + strconv.Itoa(n) + ", come back tomorrow")
		}
	}

	pl := getPlayer(caller)
	if pl == nil {
		pl = &Player{Addr: caller, LastDay: -1}
		players.Set(caller.String(), pl)
	}
	if pl.LastDay == n-1 {
		pl.Streak++
	} else {
		pl.Streak = 1
	}
	if pl.Streak > pl.BestStreak {
		pl.BestStreak = pl.Streak
	}
	pl.LastDay = n

	rank := len(d.Solves) + 1
	points := basePoints
	if rank <= len(rankBonus) {
		points += rankBonus[rank-1]
	}
	points += minInt(pl.Streak-1, maxStreakBon)

	s := &Solve{Player: caller, Rank: rank, Points: points, Height: height, Time: now}
	d.Solves = append(d.Solves, s)

	pl.Solves++
	pl.Points += points
	if rank == 1 {
		pl.Firsts++
	}
	if pl.BestRank == 0 || rank < pl.BestRank {
		pl.BestRank = rank
	}
	totalSolves++
	return submitResult{dayN: n, puzzle: p, solve: s, player: pl}
}

func ufmtSolved(r submitResult) string {
	return "Solved day #" + strconv.Itoa(r.dayN) + " " + r.puzzle.Emoji + " " + r.puzzle.Title +
		": rank #" + strconv.Itoa(r.solve.Rank) + ", +" + strconv.Itoa(r.solve.Points) +
		" points, streak " + strconv.Itoa(r.player.Streak)
}

func assertAdmin(caller address) {
	if caller != admin {
		panic("unauthorized: admin only")
	}
}

func today() int {
	return int(time.Now().Unix()/secondsPerDay - epochDay)
}

func dayKey(n int) string {
	s := strconv.Itoa(n)
	return strings.Repeat("0", 8-len(s)) + s
}

func getDay(n int) *Day {
	v := days.Get(dayKey(n))
	if v == nil {
		return nil
	}
	return v.(*Day)
}

func getPlayer(a address) *Player {
	v := players.Get(a.String())
	if v == nil {
		return nil
	}
	return v.(*Player)
}

// ---------------------------------------------------------------------------
// Puzzles, clues and grids

func addPuzzle(title, emoji, rowClues, colClues string) (int, error) {
	title = strings.TrimSpace(title)
	if title == "" || len(title) > 40 {
		return 0, errorf("title must be 1..40 bytes")
	}
	if len(emoji) > 16 {
		return 0, errorf("emoji too long")
	}
	rows, err := parseClues(rowClues)
	if err != nil {
		return 0, errorf("row clues: " + err.Error())
	}
	cols, err := parseClues(colClues)
	if err != nil {
		return 0, errorf("column clues: " + err.Error())
	}
	h, w := len(rows), len(cols)
	if h < minSide || h > maxSide || w < minSide || w > maxSide {
		return 0, errorf("size must be between 5x5 and 20x20")
	}
	sumR, sumC := 0, 0
	for i, r := range rows {
		if minLen(r) > w {
			return 0, errorf("row " + strconv.Itoa(i+1) + " clue does not fit")
		}
		sumR += sum(r)
	}
	for j, c := range cols {
		if minLen(c) > h {
			return 0, errorf("column " + strconv.Itoa(j+1) + " clue does not fit")
		}
		sumC += sum(c)
	}
	if sumR != sumC {
		return 0, errorf("row and column clues fill a different number of cells")
	}
	p := &Puzzle{ID: len(puzzles), Title: title, Emoji: emoji, W: w, H: h, RowClues: fmtClues(rows), ColClues: fmtClues(cols)}
	puzzles = append(puzzles, p)
	return p.ID, nil
}

// Rows returns the clue runs of each row. Clues are stored as compact
// strings to keep the realm's storage footprint small.
func (p *Puzzle) Rows() [][]int { return mustClues(p.RowClues) }

// Cols returns the clue runs of each column.
func (p *Puzzle) Cols() [][]int { return mustClues(p.ColClues) }

// Verify checks a grid (grid[row][col]) against the puzzle clues.
func (p *Puzzle) Verify(grid [][]bool) error {
	rows, cols := p.Rows(), p.Cols()
	if len(grid) != p.H {
		return errorf("grid has " + strconv.Itoa(len(grid)) + " rows, want " + strconv.Itoa(p.H))
	}
	for i := 0; i < p.H; i++ {
		got := runs(grid[i])
		if !equalRuns(got, rows[i]) {
			return errorf("row " + strconv.Itoa(i+1) + " reads " + fmtRuns(got) + ", clue is " + fmtRuns(rows[i]))
		}
	}
	col := make([]bool, p.H)
	for j := 0; j < p.W; j++ {
		for i := 0; i < p.H; i++ {
			col[i] = grid[i][j]
		}
		got := runs(col)
		if !equalRuns(got, cols[j]) {
			return errorf("column " + strconv.Itoa(j+1) + " reads " + fmtRuns(got) + ", clue is " + fmtRuns(cols[j]))
		}
	}
	return nil
}

// parseGrid turns "x.x./..xx" style text into a w*h boolean grid.
func parseGrid(s string, w, h int) ([][]bool, error) {
	cells := make([]bool, 0, w*h)
	for _, ch := range s {
		switch ch {
		case 'x', 'X', '#', '1', '■', '█':
			cells = append(cells, true)
		case '.', '0', '-', '_', '□':
			cells = append(cells, false)
		case '/', ',', ' ', '\n', '\t', '|', ';':
			// separators
		default:
			return nil, errorf("unexpected character " + strconv.Quote(string(ch)))
		}
		if len(cells) > w*h {
			return nil, errorf("too many cells, want " + strconv.Itoa(w*h))
		}
	}
	if len(cells) != w*h {
		return nil, errorf("got " + strconv.Itoa(len(cells)) + " cells, want " + strconv.Itoa(w*h) + " (" + strconv.Itoa(h) + " rows of " + strconv.Itoa(w) + ")")
	}
	grid := make([][]bool, h)
	for i := range grid {
		grid[i] = cells[i*w : (i+1)*w]
	}
	return grid, nil
}

func encodeGrid(grid [][]bool, w int) string {
	var sb strings.Builder
	for i, row := range grid {
		if i > 0 {
			sb.WriteByte('/')
		}
		for _, c := range row {
			if c {
				sb.WriteByte('x')
			} else {
				sb.WriteByte('.')
			}
		}
	}
	return sb.String()
}

func parseClues(s string) ([][]int, error) {
	lines := strings.Split(strings.TrimSpace(s), ";")
	out := make([][]int, 0, len(lines))
	for _, line := range lines {
		fields := strings.Fields(line)
		if len(fields) == 0 {
			return nil, errorf("empty clue line, use 0 for an empty line")
		}
		var rs []int
		for _, f := range fields {
			v, err := strconv.Atoi(f)
			if err != nil || v < 0 || v > maxSide {
				return nil, errorf("bad clue " + strconv.Quote(f))
			}
			if v == 0 {
				if len(fields) != 1 {
					return nil, errorf("0 must be alone on its line")
				}
				continue
			}
			rs = append(rs, v)
		}
		out = append(out, rs)
	}
	return out, nil
}

func mustClues(s string) [][]int {
	c, err := parseClues(s)
	if err != nil {
		panic(err.Error())
	}
	return c
}

func fmtClues(c [][]int) string {
	parts := make([]string, len(c))
	for i, r := range c {
		parts[i] = fmtRuns(r)
	}
	return strings.Join(parts, ";")
}

func runs(line []bool) []int {
	var out []int
	c := 0
	for _, v := range line {
		if v {
			c++
		} else if c > 0 {
			out = append(out, c)
			c = 0
		}
	}
	if c > 0 {
		out = append(out, c)
	}
	return out
}

func equalRuns(a, b []int) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

func fmtRuns(r []int) string {
	if len(r) == 0 {
		return "0"
	}
	parts := make([]string, len(r))
	for i, v := range r {
		parts[i] = strconv.Itoa(v)
	}
	return strings.Join(parts, " ")
}

func minInt(a, b int) int {
	if a < b {
		return a
	}
	return b
}

func sum(r []int) int {
	t := 0
	for _, v := range r {
		t += v
	}
	return t
}

func minLen(r []int) int {
	if len(r) == 0 {
		return 0
	}
	return sum(r) + len(r) - 1
}

type strErr string

func (e strErr) Error() string { return string(e) }

func errorf(s string) error { return strErr(s) }
