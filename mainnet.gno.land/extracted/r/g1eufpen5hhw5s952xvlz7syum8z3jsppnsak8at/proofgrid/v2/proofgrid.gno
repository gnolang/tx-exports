// Package proofgrid is a shared nonogram table where the chain is the referee.
//
// A board stores only the clues and the cells proven so far. To set a cell you claim
// "filled" or "empty", and the realm accepts the claim only if the cell's row or its column,
// as it stands right now, leaves no other possibility. Guesses never land, so the picture
// that appears at the end was derived, cell by cell, by the people listed under it.
//
// Nobody can finish a board alone: one address may prove at most half of its cells.
//
// Anyone can add a board. Propose solves the picture with line logic before accepting it,
// which guarantees a single solution that can be reached without guessing.
//
// The realm holds no coins and uses no randomness.
package proofgrid

import (
	"chain"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/g1eufpen5hhw5s952xvlz7syum8z3jsppnsak8at/nonogram"
)

const (
	MinSide           = 5  // smallest board side Propose accepts
	MaxSide           = 20 // largest board side Propose accepts
	MaxOpenBoards     = 40 // unfinished boards the table holds at once
	MaxOpenPerAddress = 2  // unfinished boards one address may have proposed
	MaxTitle          = 32 // title length in bytes
	MaxHands          = 250 // addresses that can take part in one board
)

// Board is one puzzle and its progress.
type Board struct {
	id      int
	title   string
	author  address
	puzzle  *nonogram.Puzzle
	cells   []byte    // row-major; nonogram.Unknown, Filled or Empty
	prover  []byte    // per cell: 1 + index into hands, or 0 while unknown (bytes store compactly)
	left    int       // cells still unknown
	hands   []address // everyone who proved a cell here, in order of arrival
	proven  []int     // proven[i] = cells proven by hands[i]
	opened  int64     // unix seconds
	solved  int64     // unix seconds, 0 while open
	closing address   // who proved the last cell
	counted bool      // whether it counts toward its author's open-board limit
}

// Player is one address's record across all boards.
type Player struct {
	cells    int // cells proven
	boards   int // boards helped
	closings int // boards where this address proved the last cell
	proposed int // boards proposed
	open     int // proposed boards that are still unfinished
}

var (
	boards    avl.Tree // boardKey(id) -> *Board
	players   avl.Tree // address -> *Player
	known     avl.Tree // clue signature -> board id, to refuse duplicates
	nextID    = 1
	openCount int
	total     int // cells proven on all boards
)

func boardKey(id int) string {
	s := strconv.Itoa(id)
	return strings.Repeat("0", 8-len(s)) + s
}

func getBoard(id int) *Board {
	b, ok := boards.Get(boardKey(id)).(*Board)
	if !ok {
		panic("no board #" + strconv.Itoa(id))
	}
	return b
}

func getPlayer(addr address) *Player {
	if p, ok := players.Get(addr.String()).(*Player); ok {
		return p
	}
	p := &Player{}
	players.Set(addr.String(), p)
	return p
}

// share is the most cells one address may prove on the board.
func (b *Board) share() int {
	return (len(b.cells) + 1) / 2
}

// hand returns the index of addr in b.hands, or -1.
func (b *Board) hand(addr address) int {
	for i, a := range b.hands {
		if a == addr {
			return i
		}
	}
	return -1
}

func (b *Board) provenBy(addr address) int {
	if i := b.hand(addr); i >= 0 {
		return b.proven[i]
	}
	return 0
}

// settle writes proven cells for addr. cells and values run in parallel.
func (b *Board) settle(addr address, cells []int, values []byte) {
	if len(cells) == 0 {
		return
	}
	player := getPlayer(addr)
	i := b.hand(addr)
	if i < 0 {
		if len(b.hands) >= MaxHands {
			panic("this board already has " + strconv.Itoa(MaxHands) + " hands on it")
		}
		b.hands = append(b.hands, addr)
		b.proven = append(b.proven, 0)
		i = len(b.hands) - 1
		player.boards++
	}
	for n, cell := range cells {
		b.cells[cell] = values[n]
		b.prover[cell] = byte(i + 1)
	}
	b.proven[i] += len(cells)
	b.left -= len(cells)
	player.cells += len(cells)
	total += len(cells)
	chain.Emit("Proven", "board", strconv.Itoa(b.id), "by", addr.String(), "cells", strconv.Itoa(len(cells)))
	if b.left == 0 {
		b.solved = time.Now().Unix()
		b.closing = addr
		player.closings++
		if b.counted {
			getPlayer(b.author).open--
		}
		openCount--
		chain.Emit("Solved", "board", strconv.Itoa(b.id), "hands", strconv.Itoa(len(b.hands)))
	}
}

func cellName(v byte) string {
	if v == nonogram.Filled {
		return "filled"
	}
	return "empty"
}

// Mark claims that the cell at row and col (both counted from 1) of a board is filled or
// empty. The claim lands only if the cell's row or its column proves it; anything else
// aborts the transaction and changes nothing.
func Mark(cur realm, board int, row int, col int, filled bool) string {
	b := getBoard(board)
	caller := cur.Previous().Address()
	if b.left == 0 {
		panic("board #" + strconv.Itoa(board) + " is finished")
	}
	p := b.puzzle
	if row < 1 || row > p.H || col < 1 || col > p.W {
		panic("row must be 1 to " + strconv.Itoa(p.H) + " and col 1 to " + strconv.Itoa(p.W))
	}
	r, c := row-1, col-1
	cell := r*p.W + c
	if b.cells[cell] != nonogram.Unknown {
		panic("that cell is already proven " + cellName(b.cells[cell]))
	}
	if b.provenBy(caller) >= b.share() {
		panic("you have proven your half of this board (" + strconv.Itoa(b.share()) + " cells); the rest needs another hand")
	}
	claim := nonogram.Empty
	if filled {
		claim = nonogram.Filled
	}
	value, ok := p.Forced(b.cells, r, c)
	if !ok {
		panic("internal error: the board contradicts its clues")
	}
	if value == nonogram.Unknown {
		panic("not proven yet: row " + strconv.Itoa(row) + " (" + nonogram.ClueString(p.Rows[r]) +
			") and column " + strconv.Itoa(col) + " (" + nonogram.ClueString(p.Cols[c]) +
			") both still allow this cell to be filled or empty")
	}
	if value != claim {
		panic("refused: the clues prove this cell is not " + cellName(claim))
	}
	b.settle(caller, []int{cell}, []byte{value})
	return b.report(1)
}

// MarkLine claims several cells of one line in a single transaction.
//
// line names the line: "r3" is row 3, "c12" is column 12. marks has one character per cell
// of that line: '#' claims filled, '.' claims empty, '?' makes no claim. Cells that are
// already proven may be repeated as they are. Every claim must be proven by that line alone,
// otherwise the whole transaction aborts.
func MarkLine(cur realm, board int, line string, marks string) string {
	b := getBoard(board)
	caller := cur.Previous().Address()
	if b.left == 0 {
		panic("board #" + strconv.Itoa(board) + " is finished")
	}
	p := b.puzzle
	isRow, index := parseLine(line, p)
	length := p.W
	clue := p.Rows[0]
	var known []byte
	if isRow {
		clue = p.Rows[index]
		known = p.Row(b.cells, index)
	} else {
		length = p.H
		clue = p.Cols[index]
		known = p.Col(b.cells, index)
	}
	if len(marks) != length {
		panic("marks must have " + strconv.Itoa(length) + " characters, one per cell of " + line)
	}
	canFill, canEmpty, ok := nonogram.Deduce(clue, known)
	if !ok {
		panic("internal error: the board contradicts its clues")
	}
	cells := []int{}
	values := []byte{}
	for i := 0; i < length; i++ {
		var claim byte
		switch marks[i] {
		case '?':
			continue
		case '#':
			claim = nonogram.Filled
		case '.':
			claim = nonogram.Empty
		default:
			panic("marks may only contain '#', '.' and '?'")
		}
		at := strconv.Itoa(i + 1)
		if known[i] != nonogram.Unknown {
			if known[i] != claim {
				panic("refused: cell " + at + " of " + line + " is already proven " + cellName(known[i]))
			}
			continue
		}
		if claim == nonogram.Filled && canEmpty[i] || claim == nonogram.Empty && canFill[i] {
			panic("refused: " + line + " (" + nonogram.ClueString(clue) + ") does not prove cell " + at + " is " + cellName(claim))
		}
		cell := index*p.W + i
		if !isRow {
			cell = i*p.W + index
		}
		cells = append(cells, cell)
		values = append(values, claim)
	}
	if len(cells) == 0 {
		panic("nothing new was claimed")
	}
	if b.provenBy(caller)+len(cells) > b.share() {
		panic("that would take you past your half of this board (" + strconv.Itoa(b.share()) + " cells); claim fewer cells or leave them to another hand")
	}
	b.settle(caller, cells, values)
	return b.report(len(cells))
}

func parseLine(line string, p *nonogram.Puzzle) (isRow bool, index int) {
	if len(line) < 2 || (line[0] != 'r' && line[0] != 'c') {
		panic(`line must look like "r3" (row 3) or "c12" (column 12)`)
	}
	n, err := strconv.Atoi(line[1:])
	isRow = line[0] == 'r'
	limit := p.W
	if isRow {
		limit = p.H
	}
	if err != nil || n < 1 || n > limit {
		panic(line + " is not a line of this board")
	}
	return isRow, n - 1
}

func (b *Board) report(n int) string {
	out := "Proven: " + strconv.Itoa(n) + " cell"
	if n != 1 {
		out += "s"
	}
	if b.left == 0 {
		return out + ". Board #" + strconv.Itoa(b.id) + " is finished."
	}
	return out + ". " + strconv.Itoa(b.left) + " left on board #" + strconv.Itoa(b.id) + "."
}

// Propose adds a board. picture is the finished image, rows separated by "/", '#' for a
// filled cell and '.' for an empty one, for example ".#.#./#####/#####/.###./..#..".
//
// The realm solves the picture with line logic before accepting it. A picture that cannot be
// finished that way (it would need a guess, or has more than one solution) is refused. Only
// the clues are kept; the board starts blank. It returns the new board's number.
func Propose(cur realm, title string, picture string) int {
	return propose(cur.Previous().Address(), title, picture, true)
}

func propose(author address, title string, picture string, limited bool) int {
	title = cleanTitle(title)
	p, solution, err := nonogram.FromPicture(picture)
	if err != nil {
		panic(err.Error())
	}
	if p.W < MinSide || p.H < MinSide || p.W > MaxSide || p.H > MaxSide {
		panic("each side must be " + strconv.Itoa(MinSide) + " to " + strconv.Itoa(MaxSide) + " cells")
	}
	filled := 0
	for _, v := range solution {
		if v == nonogram.Filled {
			filled++
		}
	}
	if filled*10 < len(solution) || filled*10 > len(solution)*9 {
		panic("between 10% and 90% of the cells must be filled")
	}
	sig := signature(p)
	if id, ok := known.Get(sig).(int); ok {
		panic("that picture is already board #" + strconv.Itoa(id))
	}
	player := getPlayer(author)
	if limited {
		if openCount >= MaxOpenBoards {
			panic("the table is full; help finish a board first")
		}
		if player.open >= MaxOpenPerAddress {
			panic("you already have " + strconv.Itoa(MaxOpenPerAddress) + " unfinished boards on the table")
		}
	}
	_, left, ok := p.Solve(nil)
	if !ok || left > 0 {
		panic("refused: line logic alone cannot finish this picture (" + strconv.Itoa(left) +
			" cells stay undecided), so it would need a guess or has more than one solution")
	}

	b := &Board{
		id:     nextID,
		title:  title,
		author: author,
		puzzle: p,
		cells:  make([]byte, p.W*p.H),
		prover: make([]byte, p.W*p.H),
		left:   p.W * p.H,
		opened:  time.Now().Unix(),
		counted: limited,
	}
	boards.Set(boardKey(b.id), b)
	known.Set(sig, b.id)
	nextID++
	openCount++
	player.proposed++
	if limited {
		player.open++
	}
	chain.Emit("Proposed", "board", strconv.Itoa(b.id), "by", author.String(),
		"size", strconv.Itoa(p.W)+"x"+strconv.Itoa(p.H))
	return b.id
}

// signature identifies a puzzle by its clues.
func signature(p *nonogram.Puzzle) string {
	var sb strings.Builder
	for _, clue := range p.Rows {
		sb.WriteString(nonogram.ClueString(clue))
		sb.WriteByte('/')
	}
	sb.WriteByte('|')
	for _, clue := range p.Cols {
		sb.WriteString(nonogram.ClueString(clue))
		sb.WriteByte('/')
	}
	return sb.String()
}

// cleanTitle keeps letters, digits, spaces and a little punctuation, so a title can be
// printed anywhere on a page without being read as markup.
func cleanTitle(s string) string {
	var sb strings.Builder
	space := true
	for i := 0; i < len(s); i++ {
		ch := s[i]
		switch {
		case ch >= 'a' && ch <= 'z', ch >= 'A' && ch <= 'Z', ch >= '0' && ch <= '9',
			ch == '-', ch == '\'', ch == '!', ch == '?', ch == ',', ch == '.', ch == '&':
			sb.WriteByte(ch)
			space = false
		case ch == ' ':
			if !space {
				sb.WriteByte(' ')
			}
			space = true
		default:
			panic("the title may use letters, digits, spaces and - ' ! ? , . & only")
		}
	}
	out := strings.TrimSpace(sb.String())
	if out == "" || len(out) > MaxTitle {
		panic("the title must be 1 to " + strconv.Itoa(MaxTitle) + " characters")
	}
	return out
}

// Read-only views for other realms and scripts.

// Count returns the number of boards ever proposed and how many are still open.
func Count() (all int, open int) {
	return nextID - 1, openCount
}

// Clues returns a board's clues as text: row clues joined by "/", then "|", then column
// clues joined by "/". Runs within a clue are separated by spaces; "0" is an empty line.
func Clues(board int) string {
	p := getBoard(board).puzzle
	rows := make([]string, p.H)
	for i, clue := range p.Rows {
		rows[i] = nonogram.ClueString(clue)
	}
	cols := make([]string, p.W)
	for i, clue := range p.Cols {
		cols[i] = nonogram.ClueString(clue)
	}
	return strings.Join(rows, "/") + "|" + strings.Join(cols, "/")
}

// State returns a board as it stands: rows joined by "/", '#' filled, '.' empty, '?' unknown.
func State(board int) string {
	b := getBoard(board)
	p := b.puzzle
	var sb strings.Builder
	for r := 0; r < p.H; r++ {
		if r > 0 {
			sb.WriteByte('/')
		}
		for c := 0; c < p.W; c++ {
			sb.WriteByte("?#."[b.cells[r*p.W+c]])
		}
	}
	return sb.String()
}

// ProvenBy returns how many cells of a board addr has proven, and the most it may prove.
func ProvenBy(board int, addr address) (proven int, share int) {
	b := getBoard(board)
	return b.provenBy(addr), b.share()
}
