// Package engine is a small, deterministic Go player that runs inside the Gno
// VM. Given a goban.Board it picks the side to move's next move by scoring
// every empty point with a fixed set of rules (capture, escape from atari,
// atari, no self-atari, no filling of its own eyes, shape on the third and
// fourth lines). It needs no server, no key and no randomness: the same
// position always gets the same answer, so a realm can answer a player's move
// in the same transaction and anyone can recompute why.
//
// It plays at a beginner's level. Its value is that it cannot go offline.
package engine

import (
	"gno.land/p/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/goban"
)

// Score weights. They are exported so a reader can see the whole policy.
const (
	WeightCapture      = 120 // per captured stone
	WeightSave         = 90  // per stone rescued from atari
	WeightAtari        = 35  // per opponent stone put in atari
	WeightSelfAtari    = -80 // per own stone left in atari (when nothing is captured)
	WeightOwnEye       = -400
	WeightLiberty      = 3 // per liberty of the played group, capped at 4
	WeightFirstLine    = -25
	WeightSecondLine   = -8
	WeightThirdFourth  = 12
	WeightNearLastMove = 6
	PassBelow          = -40 // pass when the best move scores below this
)

// Choice is the engine's answer with the reason behind it.
type Choice struct {
	Pass   bool
	Point  goban.Point
	Score  int
	Reason string
	Tried  int // candidate points scored
}

// BestMove returns the move the engine would play for b.Turn. It never
// mutates b. The returned point is legal under every rule of p/goban,
// including positional superko.
func BestMove(b *goban.Board) Choice {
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
			s, why, ok := scorePoint(b, x, y, me, opp, inAtari[idx], early)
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
func scorePoint(b *goban.Board, x, y int, me, opp goban.Stone, rescues int, early bool) (int, string, bool) {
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
	line := minInt(minInt(x, y), minInt(n-1-x, n-1-y)) + 1 // 1 = edge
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

// isOwnEye reports whether (x, y) is surrounded by me on every side and on at
// least all but one diagonal (none on the edge), the usual test for an eye.
func isOwnEye(b *goban.Board, x, y int, me goban.Stone) bool {
	n := b.Size
	for d := 0; d < 4; d++ {
		nx, ny := x+dx[d], y+dy[d]
		if !b.InBounds(nx, ny) {
			continue
		}
		if b.Grid[ny*n+nx] != me {
			return false
		}
	}
	bad, edge := 0, false
	for d := 0; d < 4; d++ {
		nx, ny := x+ddx[d], y+ddy[d]
		if !b.InBounds(nx, ny) {
			edge = true
			continue
		}
		if b.Grid[ny*n+nx] == me.Opponent() {
			bad++
		}
	}
	if edge {
		return bad == 0
	}
	return bad <= 1
}

var (
	dx  = [4]int{1, -1, 0, 0}
	dy  = [4]int{0, 0, 1, -1}
	ddx = [4]int{1, 1, -1, -1}
	ddy = [4]int{1, -1, 1, -1}
)

func minInt(a, b int) int {
	if a < b {
		return a
	}
	return b
}

func absInt(a int) int {
	if a < 0 {
		return -a
	}
	return a
}
