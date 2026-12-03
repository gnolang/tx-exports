package goban

import (
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

func TestFourWaySimultaneousCapture(t *testing.T) {
	// Four isolated White stones around E5 (4,4): (4,3), (3,4), (5,4), (4,5),
	// each with only (4,4) as their last liberty.
	b, err := NewBoardWithSetup(
		9,
		[]Point{
			{4, 2}, {3, 3}, {5, 3},
			{2, 4}, {3, 5},
			{6, 4}, {5, 5},
			{4, 6},
		},
		[]Point{{4, 3}, {3, 4}, {5, 4}, {4, 5}},
		Black,
	)
	uassert.NoError(t, err)
	captured, err := b.Play(4, 4)
	uassert.NoError(t, err)
	uassert.Equal(t, 4, len(captured))
	uassert.Equal(t, 4, b.BlackCaptures)
	assertStone(t, Black, b.At(4, 4))
}

func TestAtariAndExtendEscape(t *testing.T) {
	b := mustBoard(t, 9)
	playMoves(t, b, "E5", "E6", "D6", "A1", "F6", "A2", "E7")
	// White E6 is in atari with 1 liberty at E5? No, Black is at E5! Wait:
	// E5=B, D6=B, F6=B, E7=B -> White E6 (4,3) has 0 liberties and was already captured by E7!
	uassert.Equal(t, 1, b.BlackCaptures)
	assertStone(t, Empty, b.At(4, 3))

	// Now test extending from 1 liberty to 2 liberties.
	b2 := mustBoard(t, 9)
	playMoves(t, b2, "E5", "E6", "D6", "A1", "F6")
	// White E6 has 1 liberty at E7. White extends to E7.
	_, err := b2.PlayCoord("E7")
	uassert.NoError(t, err)
	grp, libs := b2.GroupAndLiberties(4, 3)
	uassert.Equal(t, 2, len(grp))
	uassert.Equal(t, 3, len(libs))
}

func TestLadderCaptureOn9x9(t *testing.T) {
	// Classic staircase ladder from (3,3) down-right to the bottom-right corner (8,8).
	b, err := NewBoardWithSetup(
		9,
		[]Point{{3, 3}},
		[]Point{{2, 3}, {3, 2}, {2, 4}, {4, 3}},
		Black,
	)
	uassert.NoError(t, err)

	moves := []Point{
		{3, 4}, {3, 5},
		{4, 4}, {5, 4},
		{4, 5}, {4, 6},
		{5, 5}, {6, 5},
		{5, 6}, {5, 7},
		{6, 6}, {7, 6},
		{6, 7}, {6, 8},
		{7, 7}, {8, 7},
		{7, 8},
	}
	for _, m := range moves {
		_, err = b.Play(m.X, m.Y)
		uassert.NoError(t, err)
	}
	// Black chain now has 10 stones and only 1 liberty at (8,8).
	grp, libs := b.GroupAndLiberties(3, 3)
	uassert.Equal(t, 10, len(grp))
	uassert.Equal(t, 1, len(libs))

	// White plays (8,8) to capture the entire 10-stone ladder!
	captured, err := b.Play(8, 8)
	uassert.NoError(t, err)
	uassert.Equal(t, 10, len(captured))
	uassert.Equal(t, 10, b.WhiteCaptures)
}

func TestScoreWithMultipleDeadGroupsAndKomiVariants(t *testing.T) {
	// Split 9x9 with Black on left (cols 0..3), White on right (cols 5..8), col 4 empty dame.
	var bs, ws []Point
	for y := 0; y < 9; y++ {
		bs = append(bs, Point{3, y})
		ws = append(ws, Point{5, y})
	}
	// Dead White group of 2 stones inside Black territory; dead Black stone inside White territory.
	ws = append(ws, Point{1, 2}, Point{1, 3})
	bs = append(bs, Point{7, 6})

	b, err := NewBoardWithSetup(9, bs, ws, Black)
	uassert.NoError(t, err)

	dead := []Point{{1, 2}, {1, 3}, {7, 6}}
	r0, err := ScoreChinese(b, dead, 0)
	uassert.NoError(t, err)
	uassert.Equal(t, "Jigo", r0.Summary())

	r55, err := ScoreChinese(b, dead, 55)
	uassert.NoError(t, err)
	uassert.Equal(t, "W+5.5", r55.Summary())

	r75, err := ScoreChinese(b, dead, 75)
	uassert.NoError(t, err)
	uassert.Equal(t, "W+7.5", r75.Summary())
}

func TestSGF19x19RoundTripWithPassesAndMetadata(t *testing.T) {
	b := mustBoard(t, 19)
	playMoves(t, b, "Q16", "D4", "Q4", "D16", "PASS", "K10", "PASS", "PASS")
	uassert.True(t, b.IsOver())

	meta := SGFMeta{
		Event:      "Onyx Showcase",
		Date:       "2026-12-03",
		BlackName:  "g1black",
		WhiteName:  "g1white",
		Result:     "W+7.5",
		Rules:      "Chinese",
		Size:       19,
		KomiTenths: 75,
	}
	sgf := EncodeSGF(b, meta)
	b2, meta2, err := DecodeSGF(sgf)
	uassert.NoError(t, err)
	uassert.True(t, b2.IsOver())
	uassert.Equal(t, 8, b2.MoveCount())
	uassert.True(t, b.Hash == b2.Hash)
	uassert.Equal(t, "Onyx Showcase", meta2.Event)
	uassert.Equal(t, "W+7.5", meta2.Result)
	uassert.True(t, strings.Contains(sgf, ";B[pd];W[dp];B[pp];W[dd];B[];W[jj];B[];W[]"))
}

func TestMeasureGasSetupOnly19x19(t *testing.T) {
	// Baseline test to isolate single 324-stone capture gas by comparing against
	// TestBoard19x19LargeGroupCaptureWorstCase.
	var blacks, whites []Point
	for y := 0; y < 18; y++ {
		for x := 0; x < 18; x++ {
			whites = append(whites, Point{x, y})
		}
	}
	for i := 0; i < 18; i++ {
		blacks = append(blacks, Point{18, i})
	}
	for i := 1; i < 19; i++ {
		blacks = append(blacks, Point{i, 18})
	}
	b, err := NewBoardWithSetup(19, blacks, whites, Black)
	uassert.NoError(t, err)
	uassert.Equal(t, 19, b.Size)
}

func TestMeasureGasNormalMove19x19(t *testing.T) {
	b := mustBoard(t, 19)
	_, err := b.Play(15, 3)
	uassert.NoError(t, err)
}
