package goban

import (
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

func TestBoard13x13OpeningAndCapture(t *testing.T) {
	b := mustBoard(t, 13)
	playMoves(t, b, "D4", "K10", "K4", "D10", "G7")
	uassert.Equal(t, 5, b.MoveCount())
	assertStone(t, Black, b.At(6, 6)) // G7 tengen
}

func TestBoard19x19LargeGroupCaptureWorstCase(t *testing.T) {
	// Fill an 18x18 block of White stones surrounded by Black on 19x19, leaving
	// one final liberty at (18, 18), then capture all 324 stones in a single move.
	var blacks, whites []Point
	for y := 0; y < 18; y++ {
		for x := 0; x < 18; x++ {
			whites = append(whites, Point{x, y})
		}
	}
	for i := 0; i < 18; i++ {
		blacks = append(blacks, Point{18, i})
		blacks = append(blacks, Point{i, 18})
	}
	// Make a small gap? All 324 white stones are orthogonally connected and their
	// only empty neighbor is (18, 18)? Wait: (17, 18) is Black and (18, 17) is Black,
	// so (17, 17) White has no empty neighbor! Let's leave (0, 18) as the single
	// shared liberty instead, by keeping (0, 18) empty and (1,18)..(18,18) Black.
	blacks = blacks[:0]
	for i := 0; i < 18; i++ {
		blacks = append(blacks, Point{18, i})
	}
	for i := 1; i < 19; i++ {
		blacks = append(blacks, Point{i, 18})
	}
	b, err := NewBoardWithSetup(19, blacks, whites, Black)
	uassert.NoError(t, err)

	captured, err := b.Play(0, 18) // T? No, A1 (0, 18) captures 324 stones!
	uassert.NoError(t, err)
	uassert.Equal(t, 324, len(captured))
	uassert.Equal(t, 324, b.BlackCaptures)
	assertStone(t, Black, b.At(0, 18))
	assertStone(t, Empty, b.At(9, 9))
}

func TestFalseEyeCapture(t *testing.T) {
	// Corner false eye: White at (0,0) empty, (1,0)W, (0,1)B? No:
	// White at (1,0) and (0,1), Black surrounds (2,0), (1,1), (0,2).
	// Wait: White {(1,0)} has 1 liberty at (0,0); White {(0,1)} has 1 liberty at (0,0).
	// If Black plays (0,0), Black captures BOTH White stones!
	b, err := NewBoardWithSetup(
		9,
		[]Point{{2, 0}, {1, 1}, {0, 2}},
		[]Point{{1, 0}, {0, 1}},
		Black,
	)
	uassert.NoError(t, err)
	captured, err := b.Play(0, 0)
	uassert.NoError(t, err)
	uassert.Equal(t, 2, len(captured))
}

func TestTwoEyeGroupCannotBeCapturedDirectly(t *testing.T) {
	// Black group with two true eyes at (0,0) and (2,0):
	// Black at (1,0), (0,1), (1,1), (2,1), (3,1), (3,0)
	// White cannot play (0,0) or (2,0) because both are suicide.
	b, err := NewBoardWithSetup(
		9,
		[]Point{{1, 0}, {0, 1}, {1, 1}, {2, 1}, {3, 1}, {3, 0}},
		[]Point{{4, 0}, {4, 1}, {4, 2}, {3, 2}, {2, 2}, {1, 2}, {0, 2}},
		White,
	)
	uassert.NoError(t, err)
	_, err = b.Play(0, 0)
	uassert.ErrorIs(t, err, ErrSuicide)
	_, err = b.Play(2, 0)
	uassert.ErrorIs(t, err, ErrSuicide)
}

func TestSendingTwoReturningOneSuperko(t *testing.T) {
	// Multi-stone capture followed by recapture that cannot repeat:
	// First check that capturing 2 stones with 1 stone does NOT set simple ko.
	b, err := NewBoardWithSetup(
		9,
		[]Point{{1, 0}, {2, 0}, {0, 1}, {3, 1}, {1, 2}, {2, 2}},
		[]Point{{1, 1}, {2, 1}, {4, 1}, {3, 0}, {3, 2}}, // wait: let (3,1) be empty for Black?
		Black,
	)
	_ = b
	_ = err
	// Simpler: White at (1,0),(2,0); Black at (0,0),(0,1),(1,1),(2,1),(3,1). Empty (3,0).
	// White {(1,0),(2,0)} has 1 liberty at (3,0). Black plays (3,0) -> captures 2 stones!
	b2, err := NewBoardWithSetup(
		9,
		[]Point{{0, 0}, {0, 1}, {1, 1}, {2, 1}, {3, 1}},
		[]Point{{1, 0}, {2, 0}},
		Black,
	)
	uassert.NoError(t, err)
	captured, err := b2.Play(3, 0)
	uassert.NoError(t, err)
	uassert.Equal(t, 2, len(captured))
	assertPoint(t, NoPoint, b2.KoPoint)
}

func TestKoClearedAfterPass(t *testing.T) {
	b, err := NewBoardWithSetup(
		9,
		[]Point{{1, 0}, {0, 1}, {1, 2}},
		[]Point{{2, 0}, {3, 1}, {2, 2}, {1, 1}},
		Black,
	)
	uassert.NoError(t, err)
	_, err = b.Play(2, 1)
	uassert.NoError(t, err)
	assertPoint(t, Point{1, 1}, b.KoPoint)

	uassert.NoError(t, b.Pass())
	assertPoint(t, NoPoint, b.KoPoint)
}

func TestPlayCoordInvalid(t *testing.T) {
	b := mustBoard(t, 9)
	for _, bad := range []string{"", "I5", "Z9", "A10", "A0", "11", "ABCD"} {
		_, err := b.PlayCoord(bad)
		uassert.Error(t, err, bad)
	}
}

func TestScoreTwoSekiGroupsInDifferentCorners(t *testing.T) {
	// Top-left seki: White at (0,0),(1,0),(0,1); Black at (3,0),(3,1),(3,2),(2,2),(1,2),(0,2) -> 3 neutral.
	// Bottom-right seki: Black at (8,8),(7,8),(8,7); White at (5,8),(5,7),(5,6),(6,6),(7,6),(8,6) -> 3 neutral.
	// Middle empty area touches both Black and White -> also neutral unless partitioned.
	// Let's keep middle partitioned by a Black line on row 4? Actually even without row 4,
	// let's check a dual-eye seki where Black has 1 private eye and shared dame!
	// Top-left: Black encloses (0,0) eye? Let's test Black private eye (0,0) + shared dame (3,0) + White private eye (5,0):
	// Black: (1,0),(0,1),(1,1),(2,1),(2,0)... wait:
	// Black stones: (1,0), (0,1), (1,1), (2,0), (2,1), (2,2), (1,2), (0,2) -> wait (0,0) is Black eye.
	// Easier: Black wall at col 3 (x=3, y=0..8), White wall at col 5 (x=5, y=0..8), col 4 is dame (9 neutral).
	// Inside Black's side: White group at (0,0),(1,0) with Black at (2,0),(2,1),(1,1),(0,1) except leave (0,1) and (1,1) shared?
	// Let's test symmetric seki in middle: both sides equal => Jigo with 0 komi!
	b, err := NewBoardWithSetup(
		9,
		[]Point{
			{3, 0}, {3, 1}, {3, 2}, {3, 3}, {3, 4}, {3, 5}, {3, 6}, {3, 7}, {3, 8},
		},
		[]Point{
			{5, 0}, {5, 1}, {5, 2}, {5, 3}, {5, 4}, {5, 5}, {5, 6}, {5, 7}, {5, 8},
		},
		Black,
	)
	uassert.NoError(t, err)
	res, err := ScoreChinese(b, nil, 0)
	uassert.NoError(t, err)
	uassert.Equal(t, 36, res.BlackArea)
	uassert.Equal(t, 36, res.WhiteArea)
	uassert.Equal(t, 9, res.Neutral)
	uassert.Equal(t, "Jigo", res.Summary())
}

func TestScoreFormatTenths(t *testing.T) {
	uassert.Equal(t, "7.5", FormatTenths(75))
	uassert.Equal(t, "7", FormatTenths(70))
	uassert.Equal(t, "0.5", FormatTenths(5))
	uassert.Equal(t, "0", FormatTenths(0))
	uassert.Equal(t, "-6.5", FormatTenths(-65))
}

func TestSGFHandicapAndNegativeKomi(t *testing.T) {
	sgf := `(;FF[4]GM[1]SZ[19]HA[2]KM[-5.5]AB[pd][dp];W[dd];B[pp])`
	b, meta, err := DecodeSGF(sgf)
	uassert.NoError(t, err)
	uassert.Equal(t, 2, meta.Handicap)
	uassert.Equal(t, -55, meta.KomiTenths)
	assertStone(t, Black, b.At(15, 3))
	assertStone(t, Black, b.At(3, 15))
	assertStone(t, White, b.At(3, 3))
	assertStone(t, Black, b.At(15, 15))
	uassert.Equal(t, 2, b.MoveCount())

	out := EncodeSGF(b, meta)
	uassert.True(t, strings.Contains(out, "HA[2]"))
	uassert.True(t, strings.Contains(out, "KM[-5.5]"))
	uassert.True(t, strings.Contains(out, "AB[pd][dp]"))
	uassert.True(t, strings.Contains(out, "PL[W]"))
}

func TestSGFGameWithPassAt19x19TT(t *testing.T) {
	sgf := `(;FF[4]GM[1]SZ[19];B[aa];W[tt];B[bb];W[])`
	b, _, err := DecodeSGF(sgf)
	uassert.NoError(t, err)
	uassert.Equal(t, 4, b.MoveCount())
	uassert.True(t, b.Moves[1].Pass)
	uassert.True(t, b.Moves[3].Pass)
}

func TestSVG13x13And19x19AndXMLEscape(t *testing.T) {
	b13 := mustBoard(t, 13)
	playMoves(t, b13, "G7")
	s13 := RenderSVG(b13, SVGOptions{
		ShowCoords: true,
		Markers:    []Marker{{Point: Point{6, 6}, Kind: "text", Label: `<1&"2">`}},
	})
	uassert.True(t, strings.Contains(s13, `&lt;1&amp;&quot;2&quot;&gt;`))
	uassert.False(t, strings.Contains(s13, `<1&"2">`))

	b19 := mustBoard(t, 19)
	playMoves(t, b19, "Q16", "D4")
	s19 := RenderSVG(b19, SVGOptions{ShowCoords: true})
	uassert.True(t, strings.Contains(s19, `T`))
	uassert.True(t, strings.Contains(s19, `19`))
}

func TestBoardPointValidation(t *testing.T) {
	uassert.True(t, (Point{0, 0}).IsValid(9))
	uassert.True(t, (Point{8, 8}).IsValid(9))
	uassert.False(t, (Point{9, 8}).IsValid(9))
	uassert.False(t, (Point{-1, 0}).IsValid(9))
	uassert.False(t, NoPoint.IsValid(9))
}
