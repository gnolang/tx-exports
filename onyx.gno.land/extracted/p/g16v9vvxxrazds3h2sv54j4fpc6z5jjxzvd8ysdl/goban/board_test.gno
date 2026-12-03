package goban

import (
	"testing"

	"gno.land/p/nt/uassert/v0"
)

func mustBoard(t *testing.T, size int) *Board {
	t.Helper()
	b, err := NewBoard(size)
	uassert.NoError(t, err)
	return b
}

func playMoves(t *testing.T, b *Board, coords ...string) {
	t.Helper()
	for _, c := range coords {
		_, err := b.PlayCoord(c)
		uassert.NoError(t, err, "move "+c)
	}
}

func assertStone(t *testing.T, want, got Stone) {
	t.Helper()
	uassert.Equal(t, want.String(), got.String())
}

func assertPoint(t *testing.T, want, got Point) {
	t.Helper()
	uassert.True(t, want.X == got.X && want.Y == got.Y)
}

func TestNewBoardSizes(t *testing.T) {
	for _, sz := range []int{9, 13, 19} {
		b, err := NewBoard(sz)
		uassert.NoError(t, err)
		uassert.Equal(t, sz, b.Size)
		assertStone(t, Black, b.Turn)
		uassert.Equal(t, sz*sz, len(b.Grid))
		uassert.False(t, b.IsOver())
	}
	for _, bad := range []int{0, -1, 5, 7, 11, 15, 21} {
		_, err := NewBoard(bad)
		uassert.ErrorIs(t, err, ErrInvalidSize)
	}
}

func TestNewBoardWithSetup(t *testing.T) {
	b, err := NewBoardWithSetup(9, []Point{{2, 2}, {6, 6}}, []Point{{2, 6}}, White)
	uassert.NoError(t, err)
	assertStone(t, Black, b.At(2, 2))
	assertStone(t, Black, b.At(6, 6))
	assertStone(t, White, b.At(2, 6))
	assertStone(t, White, b.Turn)

	_, err = NewBoardWithSetup(9, []Point{{9, 0}}, nil, Black)
	uassert.ErrorIs(t, err, ErrOutOfBounds)

	_, err = NewBoardWithSetup(9, []Point{{2, 2}}, []Point{{2, 2}}, Black)
	uassert.ErrorIs(t, err, ErrOccupied)

	_, err = NewBoardWithSetup(9, nil, nil, Empty)
	uassert.ErrorIs(t, err, ErrInvalidTurn)
}

func TestStoneHelpers(t *testing.T) {
	assertStone(t, White, Black.Opponent())
	assertStone(t, Black, White.Opponent())
	assertStone(t, Empty, Empty.Opponent())
	uassert.Equal(t, "Black", Black.String())
	uassert.Equal(t, "White", White.String())
	uassert.Equal(t, "Empty", Empty.String())
	uassert.Equal(t, "B", Black.Char())
	uassert.Equal(t, "W", White.Char())
	uassert.Equal(t, ".", Empty.Char())
}

func TestLibertiesCenterEdgeCorner(t *testing.T) {
	b := mustBoard(t, 9)
	playMoves(t, b, "E5", "A5", "A1")
	g1, l1 := b.GroupAndLiberties(4, 4) // E5
	uassert.Equal(t, 1, len(g1))
	uassert.Equal(t, 4, len(l1))

	g2, l2 := b.GroupAndLiberties(0, 4) // A5 (edge)
	uassert.Equal(t, 1, len(g2))
	uassert.Equal(t, 3, len(l2))

	g3, l3 := b.GroupAndLiberties(0, 8) // A1 (corner)
	uassert.Equal(t, 1, len(g3))
	uassert.Equal(t, 2, len(l3))

	gEmpty, lEmpty := b.GroupAndLiberties(3, 3)
	uassert.Equal(t, 0, len(gEmpty))
	uassert.Equal(t, 0, len(lEmpty))
}

func TestConnectedGroupLiberties(t *testing.T) {
	b := mustBoard(t, 9)
	playMoves(t, b, "D5", "A1", "E5", "A2", "E6")
	g, l := b.GroupAndLiberties(4, 4)
	uassert.Equal(t, 3, len(g))
	uassert.Equal(t, 7, len(l))
}

func TestOutOfBoundsAndOccupied(t *testing.T) {
	b := mustBoard(t, 9)
	_, err := b.Play(-1, 0)
	uassert.ErrorIs(t, err, ErrOutOfBounds)
	_, err = b.Play(9, 0)
	uassert.ErrorIs(t, err, ErrOutOfBounds)
	_, err = b.Play(0, 9)
	uassert.ErrorIs(t, err, ErrOutOfBounds)

	_, err = b.Play(4, 4)
	uassert.NoError(t, err)
	_, err = b.Play(4, 4)
	uassert.ErrorIs(t, err, ErrOccupied)
}

func TestCaptureSingleCenterStone(t *testing.T) {
	b := mustBoard(t, 9)
	playMoves(t, b, "E6", "E5", "D5", "A1", "F5", "A2")
	captured, err := b.PlayCoord("E4")
	uassert.NoError(t, err)
	uassert.Equal(t, 1, len(captured))
	assertStone(t, Empty, b.At(4, 4))
	uassert.Equal(t, 1, b.BlackCaptures)
	uassert.Equal(t, 0, b.WhiteCaptures)
}

func TestCaptureCornerSingleStone(t *testing.T) {
	b := mustBoard(t, 9)
	playMoves(t, b, "B1", "A1")
	captured, err := b.PlayCoord("A2")
	uassert.NoError(t, err)
	uassert.Equal(t, 1, len(captured))
	assertStone(t, Empty, b.At(0, 8))
	uassert.Equal(t, 1, b.BlackCaptures)
}

func TestCaptureEdgeMultiStone(t *testing.T) {
	b := mustBoard(t, 9)
	playMoves(t, b, "C9", "D9", "G9", "E9", "D8", "F9", "E8", "A1")
	captured, err := b.PlayCoord("F8")
	uassert.NoError(t, err)
	uassert.Equal(t, 3, len(captured))
	uassert.Equal(t, 3, b.BlackCaptures)
	assertStone(t, Empty, b.At(3, 0))
	assertStone(t, Empty, b.At(4, 0))
	assertStone(t, Empty, b.At(5, 0))
}

func TestCaptureCornerMultiStone(t *testing.T) {
	b := mustBoard(t, 9)
	playMoves(t, b, "C9", "A9", "B8", "B9", "J1", "A8")
	captured, err := b.PlayCoord("A7")
	uassert.NoError(t, err)
	uassert.Equal(t, 3, len(captured))
	uassert.Equal(t, 3, b.BlackCaptures)
}

func TestSimultaneousMultiGroupCapture(t *testing.T) {
	blackSetup := []Point{
		{4, 2},
		{3, 3},
		{5, 3},
		{2, 4},
		{6, 4},
		{3, 5},
		{5, 5},
	}
	whiteSetup := []Point{
		{4, 3},
		{3, 4},
		{5, 4},
	}
	b, err := NewBoardWithSetup(9, blackSetup, whiteSetup, Black)
	uassert.NoError(t, err)

	captured, err := b.Play(4, 4)
	uassert.NoError(t, err)
	uassert.Equal(t, 3, len(captured))
	uassert.Equal(t, 3, b.BlackCaptures)
	assertStone(t, Empty, b.At(4, 3))
	assertStone(t, Empty, b.At(3, 4))
	assertStone(t, Empty, b.At(5, 4))
}

func TestSuicideSingleStoneForbidden(t *testing.T) {
	b := mustBoard(t, 9)
	playMoves(t, b, "E6", "A1", "D5", "A2", "F5", "A3", "E4")
	_, err := b.PlayCoord("E5")
	uassert.ErrorIs(t, err, ErrSuicide)
	assertStone(t, Empty, b.At(4, 4))
	assertStone(t, White, b.Turn)
}

func TestSuicideCornerForbidden(t *testing.T) {
	b := mustBoard(t, 9)
	playMoves(t, b, "B1", "E5", "A2")
	_, err := b.PlayCoord("A1")
	uassert.ErrorIs(t, err, ErrSuicide)
}

func TestSuicideMultiStoneForbidden(t *testing.T) {
	b, err := NewBoardWithSetup(
		9,
		[]Point{{0, 7}, {1, 7}, {2, 8}},
		[]Point{{0, 8}},
		White,
	)
	uassert.NoError(t, err)
	_, err = b.Play(1, 8)
	uassert.ErrorIs(t, err, ErrSuicide)
	assertStone(t, Empty, b.At(1, 8))
	assertStone(t, White, b.At(0, 8))
}

func TestCaptureOverridesApparentSuicide(t *testing.T) {
	b, err := NewBoardWithSetup(
		9,
		[]Point{{1, 8}, {0, 7}},
		[]Point{{2, 8}, {1, 7}, {0, 6}},
		White,
	)
	uassert.NoError(t, err)
	captured, err := b.Play(0, 8)
	uassert.NoError(t, err)
	uassert.Equal(t, 2, len(captured))
	assertStone(t, White, b.At(0, 8))
	assertStone(t, Empty, b.At(1, 8))
	assertStone(t, Empty, b.At(0, 7))
}

func TestSimpleKoRuleAndThreatResolution(t *testing.T) {
	b, err := NewBoardWithSetup(
		9,
		[]Point{{1, 0}, {0, 1}, {1, 2}},
		[]Point{{2, 0}, {3, 1}, {2, 2}, {1, 1}},
		Black,
	)
	uassert.NoError(t, err)

	captured, err := b.Play(2, 1)
	uassert.NoError(t, err)
	uassert.Equal(t, 1, len(captured))
	assertPoint(t, Point{1, 1}, b.KoPoint)

	_, err = b.Play(1, 1)
	uassert.ErrorIs(t, err, ErrSimpleKo)

	_, err = b.Play(8, 8)
	uassert.NoError(t, err)
	assertPoint(t, NoPoint, b.KoPoint)
	_, err = b.Play(7, 8)
	uassert.NoError(t, err)

	cap2, err := b.Play(1, 1)
	uassert.NoError(t, err)
	uassert.Equal(t, 1, len(cap2))
	assertPoint(t, Point{2, 1}, b.KoPoint)
}

func TestSnapbackIsLegal(t *testing.T) {
	b, err := NewBoardWithSetup(
		9,
		[]Point{{0, 2}, {1, 2}, {2, 2}, {3, 1}, {3, 0}},
		[]Point{{0, 1}, {1, 1}, {2, 1}, {2, 0}},
		Black,
	)
	uassert.NoError(t, err)

	cap1, err := b.Play(1, 0)
	uassert.NoError(t, err)
	uassert.Equal(t, 0, len(cap1))

	cap2, err := b.Play(0, 0)
	uassert.NoError(t, err)
	uassert.Equal(t, 1, len(cap2))
	assertPoint(t, NoPoint, b.KoPoint)

	cap3, err := b.Play(1, 0)
	uassert.NoError(t, err)
	uassert.Equal(t, 5, len(cap3))
	uassert.Equal(t, 5, b.BlackCaptures)
	uassert.Equal(t, 1, b.WhiteCaptures)
}

func TestPositionalSuperkoCycleForbidden(t *testing.T) {
	blackSetup := []Point{
		{1, 0}, {0, 1}, {1, 2},
		{1, 3}, {0, 4}, {1, 5}, {2, 4},
		{1, 6}, {0, 7}, {1, 8},
	}
	whiteSetup := []Point{
		{2, 0}, {3, 1}, {2, 2}, {1, 1},
		{2, 3}, {3, 4}, {2, 5},
		{2, 6}, {3, 7}, {2, 8}, {1, 7},
	}
	b, err := NewBoardWithSetup(9, blackSetup, whiteSetup, Black)
	uassert.NoError(t, err)

	_, err = b.Play(2, 1)
	uassert.NoError(t, err)
	_, err = b.Play(1, 4)
	uassert.NoError(t, err)
	_, err = b.Play(2, 7)
	uassert.NoError(t, err)
	_, err = b.Play(1, 1)
	uassert.NoError(t, err)
	_, err = b.Play(2, 4)
	uassert.NoError(t, err)
	_, err = b.Play(1, 7)
	uassert.ErrorIs(t, err, ErrSuperko)
}

func TestPassAndGameOver(t *testing.T) {
	b := mustBoard(t, 9)
	playMoves(t, b, "E5")
	uassert.NoError(t, b.Pass())
	uassert.False(t, b.IsOver())
	assertStone(t, Black, b.Turn)
	uassert.Equal(t, 1, b.PassCount)

	_, err := b.PlayCoord("D4")
	uassert.NoError(t, err)
	uassert.Equal(t, 0, b.PassCount)

	uassert.NoError(t, b.Pass())
	uassert.NoError(t, b.Pass())
	uassert.True(t, b.IsOver())

	_, err = b.PlayCoord("C3")
	uassert.ErrorIs(t, err, ErrGameOver)
	err = b.Pass()
	uassert.ErrorIs(t, err, ErrGameOver)
}

func TestCloneIndependence(t *testing.T) {
	b := mustBoard(t, 9)
	playMoves(t, b, "E5", "D4")
	c := b.Clone()
	playMoves(t, c, "F6")

	uassert.Equal(t, 2, b.MoveCount())
	uassert.Equal(t, 3, c.MoveCount())
	assertStone(t, Empty, b.At(5, 3))
	assertStone(t, Black, c.At(5, 3))
}

func TestLegalMovesAndIsLegal(t *testing.T) {
	b := mustBoard(t, 9)
	uassert.Equal(t, 81, len(b.LegalMoves()))
	playMoves(t, b, "E5")
	uassert.Equal(t, 80, len(b.LegalMoves()))
	uassert.False(t, b.IsLegal(4, 4))
	uassert.True(t, b.IsLegal(0, 0))
	uassert.False(t, b.IsLegal(-1, 0))
}
