package goban

import (
	"strconv"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

// recomputeHash rebuilds the Zobrist hash from the grid alone.
func recomputeHash(b *Board) uint64 {
	var h uint64
	for i, s := range b.Grid {
		h ^= zobristKey(i, s)
	}
	return h
}

func countStones(b *Board, s Stone) int {
	n := 0
	for _, g := range b.Grid {
		if g == s {
			n++
		}
	}
	return n
}

func countPlays(b *Board, s Stone) int {
	n := 0
	for _, m := range b.Moves {
		if m.Color == s && !m.Pass {
			n++
		}
	}
	return n
}

// Every stone a player put on the board is either still there or was captured.
func assertStoneConservation(t *testing.T, b *Board, label string) {
	t.Helper()
	blackPlaced := countPlays(b, Black) + len(b.SetupBlack)
	whitePlaced := countPlays(b, White) + len(b.SetupWhite)
	uassert.Equal(t, blackPlaced, countStones(b, Black)+b.WhiteCaptures, label+": black stones")
	uassert.Equal(t, whitePlaced, countStones(b, White)+b.BlackCaptures, label+": white stones")
}

func TestClassicGamesConserveStonesAndHash(t *testing.T) {
	for _, g := range classicShusakuGames {
		b, _, err := DecodeSGF(g.sgf)
		uassert.NoError(t, err, "game "+g.id)
		assertStoneConservation(t, b, "game "+g.id)
		uassert.Equal(t, recomputeHash(b), b.Hash, "game "+g.id+": incremental hash")
		uassert.True(t, b.SeenHashes[b.Hash], "game "+g.id+": final position recorded")
	}
}

func TestClassicGamesSGFRoundTripKeepsFinalPosition(t *testing.T) {
	for i, g := range classicShusakuGames {
		if i%10 != 0 { // every 10th game keeps the test fast; all games are replayed elsewhere
			continue
		}
		b1, meta, err := DecodeSGF(g.sgf)
		uassert.NoError(t, err, "game "+g.id)
		b2, meta2, err := DecodeSGF(EncodeSGF(b1, meta))
		uassert.NoError(t, err, "re-decode game "+g.id)
		uassert.Equal(t, b1.Hash, b2.Hash, "game "+g.id+": final position")
		uassert.Equal(t, b1.MoveCount(), b2.MoveCount(), "game "+g.id+": move count")
		uassert.Equal(t, b1.BlackCaptures, b2.BlackCaptures, "game "+g.id)
		uassert.Equal(t, b1.WhiteCaptures, b2.WhiteCaptures, "game "+g.id)
		uassert.Equal(t, meta.BlackName, meta2.BlackName, "game "+g.id)
		uassert.Equal(t, meta.Result, meta2.Result, "game "+g.id)
	}
}

func TestClassicFinalPositionsScoreEveryIntersection(t *testing.T) {
	for i, g := range classicShusakuGames {
		if i%5 != 0 {
			continue
		}
		b, _, err := DecodeSGF(g.sgf)
		uassert.NoError(t, err, "game "+g.id)
		res, err := ScoreChinese(b, nil, 0)
		uassert.NoError(t, err, "game "+g.id)
		total := res.BlackStones + res.WhiteStones + res.BlackTerritory + res.WhiteTerritory + res.Neutral
		uassert.Equal(t, 19*19, total, "game "+g.id+": every point counted once")
		terrB, terrW := 0, 0
		for _, s := range res.TerritoryMap {
			if s == Black {
				terrB++
			} else if s == White {
				terrW++
			}
		}
		uassert.Equal(t, res.BlackTerritory, terrB, "game "+g.id)
		uassert.Equal(t, res.WhiteTerritory, terrW, "game "+g.id)
	}
}

func snapshot(b *Board) (string, uint64, int, int, int, int) {
	return RenderASCII(b), b.Hash, int(b.Turn), len(b.Moves), len(b.SeenHashes), b.PassCount
}

// IsLegal must agree with Play at every intersection and must not change the board.
func assertIsLegalMatchesPlay(t *testing.T, b *Board, label string) {
	t.Helper()
	a1, h1, t1, m1, s1, p1 := snapshot(b)
	for y := 0; y < b.Size; y++ {
		for x := 0; x < b.Size; x++ {
			probe := b.Clone()
			_, err := probe.Play(x, y)
			uassert.Equal(t, err == nil, b.IsLegal(x, y), label+" at "+FormatCoord(Point{x, y}, b.Size))
		}
	}
	a2, h2, t2, m2, s2, p2 := snapshot(b)
	uassert.Equal(t, a1, a2, label+": grid unchanged")
	uassert.Equal(t, h1, h2, label+": hash unchanged")
	uassert.Equal(t, t1, t2, label+": turn unchanged")
	uassert.Equal(t, m1, m2, label+": moves unchanged")
	uassert.Equal(t, s1, s2, label+": position history unchanged")
	uassert.Equal(t, p1, p2, label+": pass count unchanged")
}

func TestIsLegalAgreesWithPlayOnEmptyBoard(t *testing.T) {
	assertIsLegalMatchesPlay(t, mustBoard(t, 9), "empty 9x9")
}

func TestIsLegalAgreesWithPlayAroundKoAndSuicide(t *testing.T) {
	b := mustBoard(t, 9)
	// Classic ko: Black E5 captures the White stone on D5; White may not retake at D5 at once.
	playMoves(t, b, "D6", "E6", "C5", "D5", "D4", "E4", "J1", "F5", "E5")
	uassert.Equal(t, "D5", FormatCoord(b.KoPoint, 9))
	uassert.False(t, b.IsLegal(3, 4), "immediate retake is ko")
	uassert.True(t, b.KoPoint != NoPoint, "ko is active")
	assertIsLegalMatchesPlay(t, b, "ko")

	s := mustBoard(t, 9)
	// White A1 would be suicide inside Black's corner.
	playMoves(t, s, "B1", "PASS", "A2")
	assertIsLegalMatchesPlay(t, s, "suicide corner")
}

func TestIsLegalAgreesWithPlayAfterClassicOpening(t *testing.T) {
	b, _, err := DecodeSGF(classicShusakuGames[0].sgf)
	uassert.NoError(t, err)
	// Rewind to an early middle-game position by replaying the first 60 moves.
	early := mustBoard(t, 19)
	for i := 0; i < 60 && i < len(b.Moves); i++ {
		m := b.Moves[i]
		if m.Pass {
			uassert.NoError(t, early.Pass())
			continue
		}
		_, err := early.Play(m.Point.X, m.Point.Y)
		uassert.NoError(t, err, "move "+strconv.Itoa(i+1))
	}
	assertIsLegalMatchesPlay(t, early, "Shusaku game 1 after 60 moves")
}

func TestRejectedMovesLeaveBoardUntouched(t *testing.T) {
	b := mustBoard(t, 9)
	playMoves(t, b, "B1", "E5", "A2")
	a, h, turn, m, s, p := snapshot(b)
	cases := []struct {
		coord string
		want  error
	}{
		{"A1", ErrSuicide},
		{"B1", ErrOccupied},
	}
	for _, c := range cases {
		_, err := b.PlayCoord(c.coord)
		uassert.ErrorIs(t, err, c.want, c.coord)
		a2, h2, turn2, m2, s2, p2 := snapshot(b)
		uassert.Equal(t, a, a2, c.coord+": grid")
		uassert.Equal(t, h, h2, c.coord+": hash")
		uassert.Equal(t, turn, turn2, c.coord+": turn")
		uassert.Equal(t, m, m2, c.coord+": moves")
		uassert.Equal(t, s, s2, c.coord+": history")
		uassert.Equal(t, p, p2, c.coord+": passes")
	}
	_, err := b.Play(9, 0)
	uassert.ErrorIs(t, err, ErrOutOfBounds)
}

func TestKoPointOnlyAfterSingleStoneRecapturableCapture(t *testing.T) {
	// Capturing two stones never creates a ko point, even if the capturing stone is alone.
	b := mustBoard(t, 9)
	playMoves(t, b, "A2", "A1", "B2", "B1", "C1")
	uassert.Equal(t, 2, b.BlackCaptures)
	uassert.True(t, b.KoPoint == NoPoint, "two-stone capture is not ko")
	uassert.True(t, b.IsLegal(0, 8) && b.IsLegal(1, 8), "White may play the freed points")

	// A single-stone capture by a stone that keeps more than one liberty is not ko either.
	c := mustBoard(t, 9)
	playMoves(t, c, "D5", "E5", "E4", "J1", "F5", "J2", "E6")
	uassert.Equal(t, 1, c.BlackCaptures)
	assertStone(t, Empty, c.At(4, 4))
	uassert.True(t, c.KoPoint == NoPoint, "capturing stone has several liberties")
}

func TestHashStaysConsistentThroughCapturesAndPasses(t *testing.T) {
	b := mustBoard(t, 9)
	moves := []string{"E5", "D5", "F5", "E4", "E6", "D6", "PASS", "D4", "F4", "E3", "C5", "PASS", "F3", "D3"}
	for i, mv := range moves {
		_, err := b.PlayCoord(mv)
		uassert.NoError(t, err, mv)
		uassert.Equal(t, recomputeHash(b), b.Hash, "after move "+strconv.Itoa(i+1)+" "+mv)
	}
	assertStoneConservation(t, b, "short game")
}

func TestCoordinatesRoundTripOnEveryPointOfEverySize(t *testing.T) {
	for _, size := range []int{9, 13, 19} {
		for y := 0; y < size; y++ {
			for x := 0; x < size; x++ {
				p := Point{x, y}
				s := FormatCoord(p, size)
				back, err := ParseCoord(s, size)
				uassert.NoError(t, err, s)
				uassert.True(t, p == back, s)
				low, err := ParseCoord(lower(s), size)
				uassert.NoError(t, err, "lowercase "+s)
				uassert.True(t, p == low, "lowercase "+s)
				sg := FormatSGFCoord(p, size)
				sp, isPass, err := ParseSGFCoord(sg, size)
				uassert.NoError(t, err, sg)
				uassert.False(t, isPass, sg)
				uassert.True(t, p == sp, sg)
			}
		}
	}
}

func lower(s string) string {
	out := []byte(s)
	for i, c := range out {
		if c >= 'A' && c <= 'Z' {
			out[i] = c + 32
		}
	}
	return string(out)
}

func TestCoordinateParsingRejectsBadInput(t *testing.T) {
	bad := map[int][]string{
		9:  {"", "I5", "J10", "K1", "A0", "Z9", "5E", "E", "E-1", "PASSS"},
		13: {"O1", "A14", "I1"},
		19: {"U1", "A20", "T0", "I10"},
	}
	for size, list := range bad {
		for _, s := range list {
			_, err := ParseCoord(s, size)
			uassert.Error(t, err, strconv.Itoa(size)+":"+s)
		}
	}
	_, isPass, err := ParseCoordOrPass("pass", 19)
	uassert.NoError(t, err)
	uassert.True(t, isPass)
	_, err = ParseCoord("PASS", 19)
	uassert.ErrorIs(t, err, ErrInvalidCoord)
	uassert.Equal(t, "PASS", FormatCoord(NoPoint, 9))
}

func TestSetupBoardsRejectBadStonesAndHonourTurn(t *testing.T) {
	_, err := NewBoardWithSetup(9, []Point{{0, 0}}, []Point{{0, 0}}, Black)
	uassert.ErrorIs(t, err, ErrOccupied)
	_, err = NewBoardWithSetup(9, []Point{{9, 0}}, nil, Black)
	uassert.ErrorIs(t, err, ErrOutOfBounds)
	_, err = NewBoardWithSetup(9, nil, nil, Empty)
	uassert.ErrorIs(t, err, ErrInvalidTurn)
	_, err = NewBoardWithSetup(11, nil, nil, Black)
	uassert.ErrorIs(t, err, ErrInvalidSize)

	b, err := NewBoardWithSetup(9, []Point{{2, 2}, {6, 6}}, nil, White)
	uassert.NoError(t, err)
	uassert.True(t, b.Turn == White)
	_, err = b.PlayCoord("E5")
	uassert.NoError(t, err)
	assertStone(t, White, b.At(4, 4))
	assertStoneConservation(t, b, "handicap")
	uassert.Equal(t, recomputeHash(b), b.Hash)
}

func TestFinishedBoardRejectsEverything(t *testing.T) {
	b := mustBoard(t, 9)
	uassert.NoError(t, b.Pass())
	uassert.NoError(t, b.Pass())
	uassert.True(t, b.IsOver())
	_, err := b.PlayCoord("E5")
	uassert.ErrorIs(t, err, ErrGameOver)
	uassert.ErrorIs(t, b.Pass(), ErrGameOver)
	uassert.False(t, b.IsLegal(4, 4))
	uassert.Equal(t, 0, len(b.LegalMoves()))
}

func TestClonedBoardsKeepSeparateHistories(t *testing.T) {
	a := mustBoard(t, 9)
	playMoves(t, a, "E5", "D5")
	c := a.Clone()
	playMoves(t, c, "F5")
	uassert.Equal(t, 2, a.MoveCount())
	uassert.Equal(t, 3, c.MoveCount())
	uassert.False(t, a.SeenHashes[c.Hash], "clone's new position must not leak into the original")
	uassert.True(t, a.At(5, 4) == Empty)
}

func TestScoreRejectsInvalidDeadStonesAndCountsDuplicatesOnce(t *testing.T) {
	b := mustBoard(t, 9)
	playMoves(t, b, "E5", "D4")
	_, err := ScoreChinese(b, []Point{{0, 0}}, 75)
	uassert.ErrorIs(t, err, ErrInvalidDeadStone)
	_, err = ScoreChinese(b, []Point{{9, 9}}, 75)
	uassert.ErrorIs(t, err, ErrInvalidDeadStone)
	res, err := ScoreChinese(b, []Point{{3, 5}, {3, 5}}, 75)
	uassert.NoError(t, err)
	uassert.Equal(t, 1, res.DeadWhite)
	uassert.Equal(t, 0, res.WhiteStones)
	uassert.Equal(t, 81, res.BlackArea)
	uassert.Equal(t, "B+73.5", res.Summary())
}

func TestStarPointsPerSize(t *testing.T) {
	uassert.Equal(t, 5, len(StarPoints(9)))
	uassert.Equal(t, 9, len(StarPoints(13))) // 4-4 corners, 4-7 sides and tengen
	uassert.Equal(t, 9, len(StarPoints(19)))
	for _, size := range []int{9, 13, 19} {
		for _, p := range StarPoints(size) {
			uassert.True(t, p.IsValid(size))
		}
	}
}
