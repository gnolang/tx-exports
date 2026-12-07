// Package tavern_puzzles is the Tavern Reversi puzzle realm for the Gnome
// Tavern Hackathon.
//
// Every day the tavern posts a new Reversi puzzle: a board position plus a
// side to move. Solve it on-chain — submit the move you think is best and
// the realm runs it through the same legal-move / flip logic as the duel
// realm. A solution only counts when it flips at least as many discs as
// the puzzle's best move, so guessing a merely legal move is rejected.
//
// Puzzles rotate daily by block time: the puzzle of Unix day N is
// puzzles[N % count]. The realm seeds itself with 7 puzzles on first use
// (one per day for a week); the tavern keeper (the deployer address below)
// can add more with AddPuzzle.
//
// The solution to a puzzle is never exposed by a getter until the asking
// player has solved it (see PuzzleSolution).
package tavern_puzzles

import (
	"strconv"
	"strings"
	"time"
)

// Cell values.
const (
	Empty = 0
	Black = 1
	White = 2
)

// puzzleAdmin is the tavern keeper: the deployer address. Only the keeper
// can add new puzzles.
var puzzleAdmin address = address("g14355sv6x5fe3q2c60ehpj2afc7et6g2l479lt4")

const realmWebPath = "/r/g14355sv6x5fe3q2c60ehpj2afc7et6g2l479lt4/tavern_puzzles"

var files = [8]string{"a", "b", "c", "d", "e", "f", "g", "h"}

var directions = [8][2]int{
	{-1, -1}, {0, -1}, {1, -1},
	{-1, 0}, {1, 0},
	{-1, 1}, {0, 1}, {1, 1},
}

// Puzzle is one daily challenge: a board position, the side to move, and
// the best move (kept hidden until solved). ExpectedFlips is public — it
// tells solvers how many discs the best move flips.
type Puzzle struct {
	ID            int
	Board         string // 64 chars '0'/'1'/'2', row-major, a1 first
	Side          int    // Black (1) or White (2) to move
	ExpectedMove  string // e.g. "d3" — never shown before solving
	ExpectedFlips int
	Solves        int // players who solved it
	Attempts      int // solution attempts (right or wrong)
}

var puzzles []*Puzzle
var solved map[address]map[int]bool // per-player set of solved puzzle IDs
var solveCount map[address]int      // per-player total solves
var seeded bool

// seedPuzzle is one of the 7 launch puzzles: a position reached in a real
// random game, whose best move is unique (it flips strictly more discs
// than any other legal move). Boards were generated and verified offline;
// each entry is board, side to move, best move, flips of the best move.
var seedPuzzles = [7][4]string{
	// After 7 moves, White to move, best e3 (3 flips).
	{"0000000000000000002100000002100000111000000120000010020000000000", "2", "e3", "3"},
	// After 8 moves, Black to move, best d6 (3 flips).
	{"0000000000000000001020000001211000022000002021000000200000000000", "1", "d6", "3"},
	// After 16 moves, Black to move, best d7 (4 flips).
	{"0000000000100000001100000012220000122010002221000010210000002010", "1", "d7", "4"},
	// After 17 moves, White to move, best c1 (4 flips).
	{"0000000000100000001100000012220000122010002221000010110000012010", "2", "c1", "4"},
	// After 24 moves, Black to move, best a5 (3 flips).
	{"1000002001100020011021200212122002212002001011000010110000010000", "1", "a5", "3"},
	// After 29 moves, White to move, best g5 (6 flips).
	{"1000002001100020011021110212111001211102102011000020112000210000", "2", "g5", "6"},
	// After 34 moves, Black to move, best h4 (5 flips).
	{"1200012002200010021221210212222001222222112011000010112000210000", "1", "h4", "5"},
}

func ensureState() {
	if solved == nil {
		solved = make(map[address]map[int]bool)
	}
	if solveCount == nil {
		solveCount = make(map[address]int)
	}
	if !seeded {
		seeded = true
		for _, s := range seedPuzzles {
			side, _ := strconv.Atoi(s[1])
			flips, _ := strconv.Atoi(s[3])
			puzzles = append(puzzles, &Puzzle{
				ID: len(puzzles) + 1, Board: s[0], Side: side,
				ExpectedMove: s[2], ExpectedFlips: flips,
			})
		}
	}
}

// ---------------------------------------------------------------------------
// Board helpers (pure functions; same rules as the duel realm)
// ---------------------------------------------------------------------------

func cellIndex(x, y int) int { return y*8 + x }

func onBoard(x, y int) bool { return x >= 0 && x < 8 && y >= 0 && y < 8 }

func otherColor(color int) int {
	if color == Black {
		return White
	}
	return Black
}

func colorName(color int) string {
	if color == Black {
		return "Black"
	}
	return "White"
}

func coordName(x, y int) string {
	return files[x] + strconv.Itoa(y+1)
}

// boardFromString parses a 64-char board string into a board slice.
// It panics on a wrong length or an invalid cell — callers validate first
// for user input; seed data is verified offline.
func boardFromString(s string) []int {
	if len(s) != 64 {
		panic("board must be 64 characters")
	}
	b := make([]int, 64)
	for i := 0; i < 64; i++ {
		switch s[i] {
		case '0':
			b[i] = Empty
		case '1':
			b[i] = Black
		case '2':
			b[i] = White
		default:
			panic("board characters must be 0, 1, or 2")
		}
	}
	return b
}

// parseCoord turns "d3" into (3, 2). It panics on a malformed coordinate.
func parseCoord(s string) (int, int) {
	if len(s) != 2 {
		panic("invalid coordinate")
	}
	x := -1
	for i, f := range files {
		if f == string(s[0]) {
			x = i
		}
	}
	if x < 0 || s[1] < '1' || s[1] > '8' {
		panic("invalid coordinate")
	}
	return x, int(s[1] - '1')
}

func canFlip(b []int, x, y, dx, dy, color int) bool {
	opp := otherColor(color)
	cx, cy := x+dx, y+dy
	seen := false
	for onBoard(cx, cy) && b[cellIndex(cx, cy)] == opp {
		seen = true
		cx += dx
		cy += dy
	}
	return seen && onBoard(cx, cy) && b[cellIndex(cx, cy)] == color
}

func isLegalMove(b []int, x, y, color int) bool {
	if !onBoard(x, y) || b[cellIndex(x, y)] != Empty {
		return false
	}
	for _, d := range directions {
		if canFlip(b, x, y, d[0], d[1], color) {
			return true
		}
	}
	return false
}

func flipsInDirection(b []int, x, y, dx, dy, color int) [][2]int {
	var flipped [][2]int
	opp := otherColor(color)
	cx, cy := x+dx, y+dy
	for onBoard(cx, cy) && b[cellIndex(cx, cy)] == opp {
		flipped = append(flipped, [2]int{cx, cy})
		cx += dx
		cy += dy
	}
	if len(flipped) > 0 && onBoard(cx, cy) && b[cellIndex(cx, cy)] == color {
		return flipped
	}
	return nil
}

// flipsFor returns every disc a move at (x, y) would flip for `color`.
func flipsFor(b []int, x, y, color int) [][2]int {
	if !onBoard(x, y) || b[cellIndex(x, y)] != Empty {
		return nil
	}
	var all [][2]int
	for _, d := range directions {
		all = append(all, flipsInDirection(b, x, y, d[0], d[1], color)...)
	}
	return all
}

func legalMoves(b []int, color int) [][2]int {
	var moves [][2]int
	for y := 0; y < 8; y++ {
		for x := 0; x < 8; x++ {
			if len(flipsFor(b, x, y, color)) > 0 {
				moves = append(moves, [2]int{x, y})
			}
		}
	}
	return moves
}

// ---------------------------------------------------------------------------
// Puzzles
// ---------------------------------------------------------------------------

func getPuzzle(puzzleID int) *Puzzle {
	ensureState()
	if puzzleID < 1 || puzzleID > len(puzzles) {
		panic("puzzle not found")
	}
	return puzzles[puzzleID-1]
}

// addPuzzleInternal validates and stores a puzzle, returning its ID.
// It panics on bad input; AddPuzzle adds the keeper-only gate on top.
func addPuzzleInternal(board string, side int, expectedMove string) int {
	ensureState()
	if len(board) != 64 {
		panic("board must be 64 characters")
	}
	b := boardFromString(board) // panics on an invalid cell
	if side != Black && side != White {
		panic("side must be 1 (Black) or 2 (White)")
	}
	ex, ey := parseCoord(expectedMove)
	flips := flipsFor(b, ex, ey, side)
	if len(flips) == 0 {
		panic("expected move must be legal for the side to move")
	}
	p := &Puzzle{
		ID: len(puzzles) + 1, Board: board, Side: side,
		ExpectedMove: expectedMove, ExpectedFlips: len(flips),
	}
	puzzles = append(puzzles, p)
	return p.ID
}

// AddPuzzle adds a new puzzle. Only the tavern keeper (the deployer
// address) can add puzzles, so the daily set stays curated.
func AddPuzzle(cur realm, board string, side int, expectedMove string) int {
	if cur.Previous().Address() != puzzleAdmin {
		panic("only the tavern keeper can add puzzles")
	}
	return addPuzzleInternal(board, side, expectedMove)
}

// SolvePuzzle submits a solution move (x, y) for a puzzle. It panics when
// the puzzle does not exist, the caller already solved it, or the move is
// illegal. It returns true when the move flips at least as many discs as
// the puzzle's best move (the solve is recorded), and false when the move
// is legal but weaker than the best move (the attempt is still counted).
func SolvePuzzle(cur realm, puzzleID int, x, y int) bool {
	ensureState()
	p := getPuzzle(puzzleID)
	caller := cur.Previous().Address()
	if solved[caller] != nil && solved[caller][puzzleID] {
		panic("puzzle already solved")
	}
	b := boardFromString(p.Board)
	if !onBoard(x, y) {
		panic("move is off the board")
	}
	flips := flipsFor(b, x, y, p.Side)
	if len(flips) == 0 {
		panic("illegal move: must flip at least one disc")
	}
	p.Attempts++
	if len(flips) < p.ExpectedFlips {
		return false
	}
	if solved[caller] == nil {
		solved[caller] = make(map[int]bool)
	}
	solved[caller][puzzleID] = true
	solveCount[caller]++
	p.Solves++
	return true
}

// ---------------------------------------------------------------------------
// Queries (read-only)
// ---------------------------------------------------------------------------

// PuzzleCount returns the number of puzzles (7 at launch, more as added).
func PuzzleCount() int {
	ensureState()
	return len(puzzles)
}

func PuzzleBoard(puzzleID int) string     { return getPuzzle(puzzleID).Board }
func PuzzleSide(puzzleID int) int         { return getPuzzle(puzzleID).Side }
func PuzzleExpectedFlips(puzzleID int) int { return getPuzzle(puzzleID).ExpectedFlips }
func PuzzleSolvers(puzzleID int) int      { return getPuzzle(puzzleID).Solves }
func PuzzleAttempts(puzzleID int) int     { return getPuzzle(puzzleID).Attempts }

// PuzzleSideString returns "black" or "white" for the side to move.
func PuzzleSideString(puzzleID int) string {
	return strings.ToLower(colorName(getPuzzle(puzzleID).Side))
}

// PuzzleLegalMoves returns the puzzle's legal moves for the side to move,
// comma-separated ("d3,c4,f5"), or "" when there are none.
func PuzzleLegalMoves(puzzleID int) string {
	p := getPuzzle(puzzleID)
	moves := legalMoves(boardFromString(p.Board), p.Side)
	parts := make([]string, len(moves))
	for i, m := range moves {
		parts[i] = coordName(m[0], m[1])
	}
	return strings.Join(parts, ",")
}

// HasSolved reports whether `addr` has solved puzzle `puzzleID`.
func HasSolved(addr address, puzzleID int) bool {
	ensureState()
	return solved[addr] != nil && solved[addr][puzzleID]
}

// PlayerSolved returns the puzzle IDs `addr` has solved, comma-separated,
// in ascending order. Empty string when none solved.
func PlayerSolved(addr address) string {
	ensureState()
	ids := []string{}
	for _, p := range puzzles {
		if solved[addr] != nil && solved[addr][p.ID] {
			ids = append(ids, strconv.Itoa(p.ID))
		}
	}
	return strings.Join(ids, ",")
}

// PlayerSolveCount returns how many puzzles `addr` has solved.
func PlayerSolveCount(addr address) int {
	ensureState()
	return solveCount[addr]
}

// PuzzleSolution returns the puzzle's best move — but only to a player who
// has already solved it. Anyone else gets "".
func PuzzleSolution(puzzleID int, addr address) string {
	p := getPuzzle(puzzleID)
	if !HasSolved(addr, puzzleID) {
		return ""
	}
	return p.ExpectedMove
}

// puzzleForDay maps a Unix day number to a puzzle ID (1-based), rotating
// through the puzzle list.
func puzzleForDay(day int64) int {
	ensureState()
	if len(puzzles) == 0 {
		panic("no puzzles yet")
	}
	return int(day%int64(len(puzzles))) + 1
}

// PuzzleOfDay returns the puzzle ID for Unix day `day` (day 0 = 1970-01-01).
func PuzzleOfDay(day int64) int {
	if day < 0 {
		panic("day cannot be negative")
	}
	return puzzleForDay(day)
}

// TodayPuzzle returns today's puzzle ID, from the block time
// (time.Now() in a realm is the block timestamp).
func TodayPuzzle() int {
	day := time.Now().Unix() / 86400
	return puzzleForDay(day)
}

// Today returns today's Unix day number (for frontends that want to show
// which day a puzzle belongs to).
func Today() int64 {
	return time.Now().Unix() / 86400
}

// PuzzleLeaderboard returns the top `top` solvers as
// "address:solved;..." ordered by solves descending, then address
// ascending. Pass 0 (or more than the solver count) for the full list.
func PuzzleLeaderboard(top int) string {
	ensureState()
	addrs := make([]address, 0, len(solveCount))
	for a, n := range solveCount {
		if n > 0 {
			addrs = append(addrs, a)
		}
	}
	for i := 1; i < len(addrs); i++ {
		for j := i; j > 0; j-- {
			a, b := addrs[j], addrs[j-1]
			if solveCount[a] > solveCount[b] || (solveCount[a] == solveCount[b] && a < b) {
				addrs[j], addrs[j-1] = addrs[j-1], addrs[j]
			} else {
				break
			}
		}
	}
	if top <= 0 || top > len(addrs) {
		top = len(addrs)
	}
	parts := make([]string, top)
	for i := 0; i < top; i++ {
		parts[i] = string(addrs[i]) + ":" + strconv.Itoa(solveCount[addrs[i]])
	}
	return strings.Join(parts, ";")
}

// ---------------------------------------------------------------------------
// Render (gnoweb)
// ---------------------------------------------------------------------------

// Render returns the realm's markdown page. With no path (or a path that is
// not a puzzle ID) it renders the puzzle hall: today's puzzle, the full
// list, and the solvers leaderboard. With a numeric path it renders that
// puzzle in full. The path is never echoed into the output.
func Render(path string) string {
	ensureState()
	path = strings.TrimPrefix(path, "/")
	if id, err := strconv.Atoi(path); err == nil {
		if id >= 1 && id <= len(puzzles) {
			return renderPuzzle(puzzles[id-1])
		}
	}
	return renderHall()
}

func shortAddr(a address) string {
	s := string(a)
	if len(s) > 12 {
		return s[:6] + "…" + s[len(s)-4:]
	}
	return s
}

func renderPuzzleBoard(p *Puzzle) string {
	b := boardFromString(p.Board)
	out := "|   | a | b | c | d | e | f | g | h |\n"
	out += "|---|---|---|---|---|---|---|---|---|\n"
	for y := 7; y >= 0; y-- {
		out += "| " + strconv.Itoa(y+1) + " |"
		for x := 0; x < 8; x++ {
			v := b[cellIndex(x, y)]
			if v == Black {
				out += " ⚫ |"
			} else if v == White {
				out += " ⚪ |"
			} else if isLegalMove(b, x, y, p.Side) {
				out += " • |"
			} else {
				out += " · |"
			}
		}
		out += "\n"
	}
	return out
}

func renderPuzzle(p *Puzzle) string {
	out := "# 🧩 Tavern Puzzle " + strconv.Itoa(p.ID) + "\n\n"
	out += "**Side to move:** " + colorName(p.Side) + "\n\n"
	out += "**Best move flips:** " + strconv.Itoa(p.ExpectedFlips) + " discs — find a move that flips at least that many.\n\n"
	out += "**Solved by:** " + strconv.Itoa(p.Solves) + " players (" + strconv.Itoa(p.Attempts) + " attempts)\n\n"
	out += renderPuzzleBoard(p)
	out += "\n• = legal move for the side to move. Submit your answer with `SolvePuzzle(" + strconv.Itoa(p.ID) + ", x, y)` — file `x` (0=a … 7=h), rank `y` (0=1 … 7=8).\n\n"
	out += "[← Back to the puzzle hall](" + realmWebPath + ")\n"
	return out
}

func renderHall() string {
	out := "# 🧩 Tavern Puzzles\n\n"
	out += "A new Reversi puzzle every day. Find the best move — the one that\n"
	out += "flips the most discs — and prove it on-chain with `SolvePuzzle`.\n\n"
	today := TodayPuzzle()
	out += "## Today's puzzle\n\n"
	out += "- **Puzzle " + strconv.Itoa(today) + "** — " + colorName(puzzles[today-1].Side) + " to move, best move flips " + strconv.Itoa(puzzles[today-1].ExpectedFlips) + " — [solve it](" + realmWebPath + ":" + strconv.Itoa(today) + ")\n\n"
	out += "## All puzzles\n\n"
	for _, p := range puzzles {
		mark := ""
		if p.ID == today {
			mark = " ⭐ today"
		}
		out += "- **Puzzle " + strconv.Itoa(p.ID) + "** — " + colorName(p.Side) + " to move — best flips " + strconv.Itoa(p.ExpectedFlips) + " — solved by " + strconv.Itoa(p.Solves) + mark + " — [view](" + realmWebPath + ":" + strconv.Itoa(p.ID) + ")\n"
	}
	out += "\n## Solvers leaderboard\n\n"
	board := PuzzleLeaderboard(10)
	if board == "" {
		out += "_No solvers yet — be the first!_\n"
		return out
	}
	out += "| # | Player | Solved |\n"
	out += "|---|---|---|\n"
	for i, entry := range strings.Split(board, ";") {
		parts := strings.Split(entry, ":")
		if len(parts) != 2 {
			continue
		}
		medal := strconv.Itoa(i + 1)
		if i == 0 {
			medal = "🥇"
		} else if i == 1 {
			medal = "🥈"
		} else if i == 2 {
			medal = "🥉"
		}
		out += "| " + medal + " | " + shortAddr(address(parts[0])) + " | " + parts[1] + " |\n"
	}
	return out
}
