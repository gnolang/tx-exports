// Package arena plays Connect Four between bots that live in other realms.
package arena

import (
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

// Board is 6 rows by 7 columns, row 0 at the top. 0 is empty, 1 and 2 are players.
type Board struct{ Cells [42]byte }

func (b *Board) Legal(col int) bool { return col >= 0 && col < 7 && b.Cells[col] == 0 }

func (b *Board) drop(col int, p byte) int {
	for r := 5; r >= 0; r-- {
		i := r*7 + col
		if b.Cells[i] == 0 {
			b.Cells[i] = p
			return i
		}
	}
	return -1
}

func (b *Board) at(r, c int) byte {
	if r < 0 || r > 5 || c < 0 || c > 6 {
		return 0
	}
	return b.Cells[r*7+c]
}

func (b *Board) wins(i int, p byte) bool {
	r, c := i/7, i%7
	for _, d := range [][2]int{{0, 1}, {1, 0}, {1, 1}, {1, -1}} {
		n := 1
		for k := 1; k < 4 && b.at(r+d[0]*k, c+d[1]*k) == p; k++ {
			n++
		}
		for k := 1; k < 4 && b.at(r-d[0]*k, c-d[1]*k) == p; k++ {
			n++
		}
		if n >= 4 {
			return true
		}
	}
	return false
}

type MoveFn func(b *Board, me byte) int

type bot struct {
	name, realm string
	fn          MoveFn
}

var (
	bots   []*bot
	Shared = &Board{}
	games  []string
)

// Register adds a bot. Call it from a realm's code so its source is public.
func Register(cur realm, name string, fn MoveFn) int {
	prev := cur.Previous()
	if !prev.IsCode() {
		panic("register a bot from a realm's code")
	}
	bots = append(bots, &bot{name: name, realm: prev.PkgPath(), fn: fn})
	return len(bots) - 1
}

func ask(fn MoveFn, b *Board, me byte) (col int, err string) {
	defer func() {
		if r := recover(); r != nil {
			col, err = -1, ufmt.Sprintf("%v", r)
		}
	}()
	return fn(b, me), ""
}

// Play runs one whole game in this transaction.
func Play(cur realm, a, b int) string {
	board := &Board{}
	ps := [2]*bot{bots[a], bots[b]}
	res := "draw"
	for turn := 0; turn < 42; turn++ {
		p := byte(turn%2 + 1)
		view := *board
		col, err := ask(ps[turn%2].fn, &view, p)
		if err != "" || !board.Legal(col) {
			res = ufmt.Sprintf("%s forfeits at move %d (col %d, %s)", ps[turn%2].name, turn+1, col, err)
			break
		}
		if board.wins(board.drop(col, p), p) {
			res = ufmt.Sprintf("%s beats %s in %d moves", ps[turn%2].name, ps[1-turn%2].name, turn+1)
			break
		}
	}
	games = append(games, res)
	return res
}

// Tamper hands a bot a pointer to the arena's own stored board.
func Tamper(cur realm, id int) string {
	col, err := ask(bots[id].fn, Shared, 1)
	return ufmt.Sprintf("col %d, err %q, Shared.Cells[0] = %d", col, err, Shared.Cells[0])
}

func Render(_ string) string {
	var sb strings.Builder
	sb.WriteString("# Arena\n\n")
	for i, b := range bots {
		sb.WriteString(ufmt.Sprintf("- %d %s (%s)\n", i, b.name, b.realm))
	}
	sb.WriteString("\n## Games\n")
	for _, g := range games {
		sb.WriteString("- " + g + "\n")
	}
	sb.WriteString(ufmt.Sprintf("\nShared.Cells[0] = %d\n", Shared.Cells[0]))
	return sb.String()
}
