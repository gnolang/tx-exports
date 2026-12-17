package engine

import (
	"testing"

	"gno.land/p/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/goban"
)

// refBestMove is the engine as deployed on 9 Dec, kept to prove the faster BestMove
// picks exactly the same moves. It never
// mutates b. The returned point is legal under every rule of p/goban,
// including positional superko.
func refBestMove(b *goban.Board) Choice {
	if b.IsOver() {
		return Choice{Pass: true, Reason: "game over"}
	}
	me := b.Turn
	opp := me.Opponent()
	n := b.Size

	// Own groups currently in atari: the point that rescues them is valuable.
	inAtari := make([]int, n*n) // idx -> size of own group whose last liberty it is
	seen := make([]bool, n*n)
	for y := 0; y < n; y++ {
		for x := 0; x < n; x++ {
			idx := y*n + x
			if seen[idx] || b.Grid[idx] != me {
				continue
			}
			grp, libs := b.GroupAndLiberties(x, y)
			for _, p := range grp {
				seen[p.Y*n+p.X] = true
			}
			if len(libs) == 1 {
				l := libs[0]
				inAtari[l.Y*n+l.X] += len(grp)
			}
		}
	}

	best := Choice{Pass: true, Score: PassBelow, Reason: "no move worth playing"}
	tried := 0
	early := b.MoveCount() < n*2
	for y := 0; y < n; y++ {
		for x := 0; x < n; x++ {
			idx := y*n + x
			if b.Grid[idx] != goban.Empty {
				continue
			}
			if b.KoPoint.X == x && b.KoPoint.Y == y {
				continue
			}
			s, why, ok := refScorePoint(b, x, y, me, opp, inAtari[idx], early)
			if !ok {
				continue
			}
			tried++
			// Deterministic tie-break from the position hash, so equal
			// scores do not always resolve to the same corner.
			tb := int((b.Hash ^ uint64(idx)*0x9e3779b97f4a7c15) >> 61)
			s = s*8 + tb
			if best.Pass || s > best.Score {
				if !b.IsLegal(x, y) { // superko and anything else place() checks
					continue
				}
				best = Choice{Point: goban.Point{X: x, Y: y}, Score: s, Reason: why}
			}
		}
	}
	best.Tried = tried
	if !best.Pass {
		best.Score = best.Score / 8
		if best.Score < PassBelow {
			return Choice{Pass: true, Score: best.Score, Reason: "every remaining move fills an own eye or self-ataris", Tried: tried}
		}
	}
	return best
}

// scorePoint plays (x, y) for me on a scratch copy and scores the result.
func refScorePoint(b *goban.Board, x, y int, me, opp goban.Stone, rescues int, early bool) (int, string, bool) {
	n := b.Size
	if isOwnEye(b, x, y, me) {
		return WeightOwnEye, "fills own eye", true
	}
	grid := make([]goban.Stone, len(b.Grid))
	copy(grid, b.Grid)
	scratch := &goban.Board{
		Size:       n,
		Grid:       grid,
		Turn:       me,
		KoPoint:    b.KoPoint,
		Hash:       b.Hash,
		SeenHashes: map[uint64]bool{},
	}
	captured, err := scratch.Play(x, y)
	if err != nil {
		return 0, "", false
	}
	score := 0
	why := "shape"
	if c := len(captured); c > 0 {
		score += c * WeightCapture
		why = "captures"
	}
	grp, libs := scratch.GroupAndLiberties(x, y)
	if rescues > 0 && len(libs) >= 2 {
		score += rescues * WeightSave
		if why == "shape" {
			why = "escapes atari"
		}
	}
	if len(libs) == 1 && len(captured) == 0 {
		score += len(grp) * WeightSelfAtari
		why = "self-atari"
	}
	l := len(libs)
	if l > 4 {
		l = 4
	}
	score += l * WeightLiberty

	// Opponent groups put in atari by this move.
	for d := 0; d < 4; d++ {
		nx, ny := x+dx[d], y+dy[d]
		if !scratch.InBounds(nx, ny) || scratch.Grid[ny*n+nx] != opp {
			continue
		}
		og, ol := scratch.GroupAndLiberties(nx, ny)
		if len(ol) == 1 && len(libs) >= 2 {
			score += len(og) * WeightAtari
			if why == "shape" {
				why = "ataris"
			}
		}
	}

	// Position on the board.
	last := n - 1
	line := minInt(minInt(x, y), minInt(last-x, last-y)) + 1 // 1 = edge
	switch {
	case line == 1:
		score += WeightFirstLine
	case line == 2:
		score += WeightSecondLine
	case early && (line == 3 || line == 4):
		score += WeightThirdFourth
	}
	if b.HasLastMove && !b.LastMove.Pass {
		lx, ly := b.LastMove.Point.X, b.LastMove.Point.Y
		if absInt(lx-x)+absInt(ly-y) <= 2 {
			score += WeightNearLastMove
		}
	}
	return score, why, true
}


// TestSameMovesAsBefore plays engine-against-engine games from several openings on
// 9x9, 13x13 and 19x19 and checks, at every position, that BestMove returns the same
// point, score, reason and count as the version it replaced.
func TestSameMovesAsBefore(t *testing.T) {
	openings := []struct {
		size  int
		moves []string
		plies int
	}{
		{9, nil, 200},
		{9, []string{"E5", "C3", "G7"}, 200},
		{9, []string{"C3", "D4", "D3", "E4", "E3", "F4"}, 200},
		{13, []string{"D4", "K10", "K4", "D10"}, 120},
		{19, []string{"D4", "Q16", "Q4", "D16", "C3"}, 60},
	}
	positions := 0
	for _, o := range openings {
		b, _ := goban.NewBoard(o.size)
		for _, c := range o.moves {
			if _, err := b.PlayCoord(c); err != nil {
				t.Fatalf("opening %v: %v", o.moves, err)
			}
		}
		for i := 0; i < o.plies && !b.IsOver(); i++ {
			got, want := BestMove(b), refBestMove(b)
			if got != want {
				t.Fatalf("size %d opening %v ply %d: got %+v, want %+v", o.size, o.moves, i, got, want)
			}
			positions++
			if got.Pass {
				b.Pass()
				continue
			}
			if _, err := b.Play(got.Point.X, got.Point.Y); err != nil {
				t.Fatalf("illegal %+v: %v", got, err)
			}
		}
	}
	if positions < 300 {
		t.Fatalf("only %d positions compared", positions)
	}
}
