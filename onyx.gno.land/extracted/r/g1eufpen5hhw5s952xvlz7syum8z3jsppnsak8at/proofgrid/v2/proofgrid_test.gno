package proofgrid

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/g1eufpen5hhw5s952xvlz7syum8z3jsppnsak8at/nonogram"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
	host  = testutils.TestAddress("host")
)

// testing.SetRealm only holds for the function that calls it, so each test sets its caller
// inline instead of through a helper.

// The tests share the realm's state and run in file order: the first test sets the table,
// boards 1 to 6 are used by the next tests, and later tests add boards 7 and up.

func TestSetTable(cur realm, t *testing.T) {
	// Nothing is laid out when the package is added.
	all, open := Count()
	uassert.Equal(t, 0, all)
	uassert.True(t, strings.Contains(Render(""), "The table is not set yet"))

	testing.SetRealm(testing.NewUserRealm(host))
	uassert.Equal(t, "The table is set: 6 boards to solve.", SetTable(cross(cur)))
	uassert.AbortsContains(t, cur, "the table is already set", func() { SetTable(cross(cur)) })
	uassert.False(t, strings.Contains(Render(""), "The table is not set yet"))

	all, open = Count()
	uassert.Equal(t, 6, all)
	uassert.Equal(t, 6, open)
	uassert.Equal(t, "?????/?????/?????/?????/?????", State(1))
	uassert.Equal(t, "1 1/5/5/3/1|2/4/4/4/2", Clues(1))
	// The starter boards belong to whoever set the table and do not use up their two slots.
	uassert.True(t, getBoard(1).author == host)
	uassert.Equal(t, 0, getPlayer(getBoard(1).author).open)
	uassert.Equal(t, 6, getPlayer(getBoard(1).author).proposed)
	for id := 1; id <= 6; id++ {
		b := getBoard(id)
		uassert.Equal(t, len(b.cells), b.left)
		uassert.True(t, strings.Contains(Render("b/"+itoa(id)), b.title))
	}
}

func TestMarkAcceptsOnlyProvenCells(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	// Row 2 of the heart is a run of 5 in a row of 5: every cell is proven filled.
	uassert.Equal(t, "Proven: 1 cell. 24 left on board #1.", Mark(cross(cur), 1, 2, 1, true))
	uassert.Equal(t, "?????/#????/?????/?????/?????", State(1))

	// Row 1 (1 1) and column 1 (2) both still allow either value for the corner.
	uassert.AbortsContains(t, cur, "not proven yet", func() { Mark(cross(cur), 1, 1, 1, true) })
	uassert.AbortsContains(t, cur, "not proven yet", func() { Mark(cross(cur), 1, 1, 1, false) })
	// A claim the clues contradict.
	uassert.AbortsContains(t, cur, "refused: the clues prove this cell is not empty", func() { Mark(cross(cur), 1, 2, 2, false) })
	// A cell that is already proven, a cell off the board, a board that does not exist.
	uassert.AbortsContains(t, cur, "already proven filled", func() { Mark(cross(cur), 1, 2, 1, true) })
	uassert.AbortsContains(t, cur, "row must be 1 to 5", func() { Mark(cross(cur), 1, 6, 1, true) })
	uassert.AbortsContains(t, cur, "row must be 1 to 5", func() { Mark(cross(cur), 1, 1, 0, true) })
	uassert.AbortsContains(t, cur, "no board #99", func() { Mark(cross(cur), 99, 1, 1, true) })

	// Nothing above changed the board.
	uassert.Equal(t, "?????/#????/?????/?????/?????", State(1))
	proven, share := ProvenBy(1, alice)
	uassert.Equal(t, 1, proven)
	uassert.Equal(t, 13, share)
}

// nextProven returns the first unknown cell that its row or column proves, or -1.
func nextProven(b *Board) (cell int, value byte) {
	p := b.puzzle
	for i := range b.cells {
		if b.cells[i] != nonogram.Unknown {
			continue
		}
		if v, _ := p.Forced(b.cells, i/p.W, i%p.W); v != nonogram.Unknown {
			return i, v
		}
	}
	return -1, nonogram.Unknown
}

func TestNobodyFinishesAlone(cur realm, t *testing.T) {
	b := getBoard(1)
	// Alice proves cells until she reaches her half (she already has 1).
	testing.SetRealm(testing.NewUserRealm(alice))
	for b.provenBy(alice) < b.share() {
		cell, v := nextProven(b)
		if cell < 0 {
			t.Fatalf("no proven cell left with %d unknown", b.left)
		}
		Mark(cross(cur), 1, cell/5+1, cell%5+1, v == nonogram.Filled)
	}
	uassert.Equal(t, 12, b.left)
	cell, v := nextProven(b)
	uassert.AbortsContains(t, cur, "you have proven your half of this board (13 cells)", func() {
		Mark(cross(cur), 1, cell/5+1, cell%5+1, v == nonogram.Filled)
	})
	uassert.AbortsContains(t, cur, "past your half", func() {
		MarkLine(cross(cur), 1, "r"+itoa(cell/5+1), strings.Repeat("?", cell%5)+string("?#."[v])+strings.Repeat("?", 4-cell%5))
	})

	// Bob finishes it.
	testing.SetRealm(testing.NewUserRealm(bob))
	last := ""
	for b.left > 0 {
		cell, v := nextProven(b)
		if cell < 0 {
			t.Fatalf("no proven cell left with %d unknown", b.left)
		}
		last = Mark(cross(cur), 1, cell/5+1, cell%5+1, v == nonogram.Filled)
	}
	uassert.Equal(t, "Proven: 1 cell. Board #1 is finished.", last)
	uassert.Equal(t, ".#.#./#####/#####/.###./..#..", State(1))
	uassert.Equal(t, 2, len(b.hands))
	uassert.Equal(t, 13, b.proven[0])
	uassert.Equal(t, 12, b.proven[1])
	uassert.True(t, b.closing == bob)
	uassert.True(t, b.solved > 0)
	_, open := Count()
	uassert.Equal(t, 5, open)
	uassert.AbortsContains(t, cur, "board #1 is finished", func() { Mark(cross(cur), 1, 1, 1, true) })
	uassert.AbortsContains(t, cur, "board #1 is finished", func() { MarkLine(cross(cur), 1, "r1", ".#.#.") })

	pa, pb := getPlayer(alice), getPlayer(bob)
	uassert.Equal(t, 13, pa.cells)
	uassert.Equal(t, 1, pa.boards)
	uassert.Equal(t, 0, pa.closings)
	uassert.Equal(t, 12, pb.cells)
	uassert.Equal(t, 1, pb.closings)
	uassert.Equal(t, 25, total)

	page := Render("b/1")
	uassert.True(t, strings.Contains(page, "finished on"))
	uassert.True(t, strings.Contains(page, "data:image/svg+xml;base64,"))
	uassert.False(t, strings.Contains(page, "[□]"), "a finished board offers no cell to claim")
	uassert.True(t, strings.Contains(Render(""), "## Finished"))
	uassert.True(t, strings.Contains(Render("done"), "#1 Heart"))
	uassert.True(t, strings.Contains(Render("p/"+alice.String()), "| Cells proven | 13 |"))
}

func TestMarkLine(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(carol))
	// Board 2 is the 8x8 mug; its bottom row is a run of 8.
	uassert.Equal(t, "8", strings.Split(strings.Split(Clues(2), "|")[0], "/")[7])
	uassert.AbortsContains(t, cur, "marks must have 8 characters", func() { MarkLine(cross(cur), 2, "r8", "###") })
	uassert.AbortsContains(t, cur, "marks may only contain", func() { MarkLine(cross(cur), 2, "r8", "####x###") })
	uassert.AbortsContains(t, cur, "does not prove cell 3 is empty", func() { MarkLine(cross(cur), 2, "r8", "##.#####") })
	uassert.AbortsContains(t, cur, "nothing new was claimed", func() { MarkLine(cross(cur), 2, "r8", "????????") })
	uassert.AbortsContains(t, cur, `line must look like`, func() { MarkLine(cross(cur), 2, "x8", "########") })
	uassert.AbortsContains(t, cur, "r9 is not a line of this board", func() { MarkLine(cross(cur), 2, "r9", "########") })
	uassert.Equal(t, strings.Repeat("????????/", 7)+"????????", State(2))

	uassert.Equal(t, "Proven: 5 cells. 59 left on board #2.", MarkLine(cross(cur), 2, "r8", "###??##?"))
	// Repeating proven cells is allowed; only the new ones count.
	uassert.Equal(t, "Proven: 3 cells. 56 left on board #2.", MarkLine(cross(cur), 2, "r8", "########"))
	uassert.AbortsContains(t, cur, "is already proven filled", func() { MarkLine(cross(cur), 2, "r8", ".???????") })

	// Row 1 of the mug is empty; a column claim works the same way.
	uassert.Equal(t, "Proven: 8 cells. 48 left on board #2.", MarkLine(cross(cur), 2, "r1", "........"))
	// Column 1 is "1": with row 8 filled, every other cell of the column is proven empty.
	uassert.Equal(t, "Proven: 6 cells. 42 left on board #2.", MarkLine(cross(cur), 2, "c1", "?......#"))
	proven, share := ProvenBy(2, carol)
	uassert.Equal(t, 22, proven)
	uassert.Equal(t, 32, share)
}

func TestPropose(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(carol))
	plus := "..#../..#../#####/..#../..#.."
	id := Propose(cross(cur), "  Plus   sign ", plus)
	uassert.Equal(t, 7, id)
	b := getBoard(7)
	uassert.Equal(t, "Plus sign", b.title)
	uassert.True(t, b.author == carol)
	uassert.Equal(t, "?????/?????/?????/?????/?????", State(7))

	uassert.AbortsContains(t, cur, "that picture is already board #7", func() { Propose(cross(cur), "Again", plus) })
	// Five cells on a diagonal: every permutation has the same clues.
	uassert.AbortsContains(t, cur, "line logic alone cannot finish this picture", func() {
		Propose(cross(cur), "Diagonal", "#..../.#.../..#../...#./....#")
	})
	uassert.AbortsContains(t, cur, "each side must be 5 to 20 cells", func() { Propose(cross(cur), "Tiny", "##/##") })
	uassert.AbortsContains(t, cur, "every row must have the same length", func() { Propose(cross(cur), "Ragged", "#####/####/#####/#####/#####") })
	uassert.AbortsContains(t, cur, "use '#' for filled", func() { Propose(cross(cur), "Letters", "#####/##x##/#####/#####/#####") })
	uassert.AbortsContains(t, cur, "between 10% and 90%", func() { Propose(cross(cur), "Full", "#####/#####/#####/#####/#####") })
	uassert.AbortsContains(t, cur, "the title may use", func() { Propose(cross(cur), "[x](y)", "#####/#...#/#...#/#...#/#####") })
	uassert.AbortsContains(t, cur, "the title must be 1 to 32", func() { Propose(cross(cur), "   ", "#####/#...#/#...#/#...#/#####") })

	uassert.Equal(t, 8, Propose(cross(cur), "Frame", "#####/#...#/#...#/#...#/#####"))
	uassert.AbortsContains(t, cur, "you already have 2 unfinished boards", func() {
		Propose(cross(cur), "Bar", "...../...../#####/...../.....")
	})
	all, open := Count()
	uassert.Equal(t, 8, all)
	uassert.Equal(t, 7, open)
}

func TestFinishingFreesTheProposer(cur realm, t *testing.T) {
	b := getBoard(8) // the frame, proposed by carol
	hands := []address{alice, bob}
	for turn := 0; b.left > 0; turn++ {
		testing.SetRealm(testing.NewUserRealm(hands[turn%2]))
		cell, v := nextProven(b)
		if cell < 0 {
			t.Fatalf("no proven cell left with %d unknown", b.left)
		}
		Mark(cross(cur), 8, cell/5+1, cell%5+1, v == nonogram.Filled)
	}
	uassert.Equal(t, 1, getPlayer(carol).open)
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.Equal(t, 9, Propose(cross(cur), "Bar", "...../...../#####/...../....."))
}

func TestRenderPages(t *testing.T) {
	home := Render("")
	uassert.True(t, strings.Contains(home, "# Proofgrid"))
	uassert.True(t, strings.Contains(home, "## Open boards"))
	uassert.True(t, strings.Contains(home, "[#2 Mug]("))
	uassert.True(t, strings.Contains(home, "## Most cells proven"))

	board := Render("b/3")
	uassert.True(t, strings.Contains(board, "# #3 Key"))
	uassert.True(t, strings.Contains(board, ":b/3/1/1)"))
	uassert.True(t, strings.Contains(board, "$help&func=MarkLine&board=3"))

	cell := Render("b/3/2/4")
	uassert.True(t, strings.Contains(cell, "row 2, column 4"))
	uassert.True(t, strings.Contains(cell, "$help&func=Mark&board=3&row=2&col=4&filled=true"))
	uassert.True(t, strings.Contains(cell, "$help&func=Mark&board=3&row=2&col=4&filled=false"))

	proven := Render("b/2/8/1")
	uassert.True(t, strings.Contains(proven, "This cell is proven **filled**"))
	uassert.False(t, strings.Contains(proven, "$help"))

	uassert.True(t, strings.Contains(Render("rules"), "# How Proofgrid works"))
	for _, path := range []string{"nope", "b/0", "b/999", "b/x", "b/3/0/1", "b/3/1/99", "b/3/1", "p", "rules/x"} {
		uassert.True(t, strings.Contains(Render(path), "# Nothing here"), path)
	}
	uassert.True(t, strings.Contains(Render("p/g1nobody"), "# Unknown hand"))
}
