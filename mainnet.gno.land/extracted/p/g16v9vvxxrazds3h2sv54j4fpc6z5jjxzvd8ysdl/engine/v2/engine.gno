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
//
// Every group on the board and its liberties are found once; each candidate
// point is then scored from those groups, without copying the board and
// playing the stone. The answer is the same as playing it out (see
// TestSameMovesAsBefore); only the gas is lower.
func BestMove(b *goban.Board) Choice {
	if b.IsOver() {
		return Choice{Pass: true, Reason: "game over"}
	}
	me := b.Turn
	opp := me.Opponent()
	n := b.Size
	g := findGroups(b)

	// Own groups currently in atari: the point that rescues them is valuable.
	inAtari := make([]int, n*n) // idx -> size of own group whose last liberty it is
	for gi := range g.stones {
		if g.color[gi] == me && len(g.libs[gi]) == 1 {
			inAtari[g.libs[gi][0]] += len(g.stones[gi])
		}
	}

	sc := &scratch{mark: make([]int, n*n)}
	best := Choice{Pass: true, Score: PassBelow, Reason: "no move worth playing"}
	tried := 0
	early := b.MoveCount() < n*2
	// Candidates in scan order. The best is the highest score, the earliest on a
	// tie, that is also legal; only the winners are checked for superko, highest
	// first, instead of every point that once led the scan.
	var cands []candidate
	for y := 0; y < n; y++ {
		for x := 0; x < n; x++ {
			idx := y*n + x
			if b.Grid[idx] != goban.Empty {
				continue
			}
			if b.KoPoint.X == x && b.KoPoint.Y == y {
				continue
			}
			s, why, ok := scorePoint(b, g, sc, x, y, me, opp, inAtari[idx], early)
			if !ok {
				continue
			}
			tried++
			// Deterministic tie-break from the position hash, so equal
			// scores do not always resolve to the same corner.
			tb := int((b.Hash ^ uint64(idx)*0x9e3779b97f4a7c15) >> 61)
			cands = append(cands, candidate{x: x, y: y, score: s*8 + tb, why: why})
		}
	}
	for len(cands) > 0 {
		top := 0
		for i := 1; i < len(cands); i++ {
			if cands[i].score > cands[top].score {
				top = i
			}
		}
		c := cands[top]
		if b.IsLegal(c.x, c.y) { // superko and anything else place() checks
			best = Choice{Point: goban.Point{X: c.x, Y: c.y}, Score: c.score, Reason: c.why}
			break
		}
		cands = append(cands[:top], cands[top+1:]...)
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

type candidate struct {
	x, y  int
	score int
	why   string
}

// groups holds every group on the board: id per point (-1 when empty), and per
// group its colour, stones and distinct liberties as point indexes.
type groups struct {
	id     []int
	color  []goban.Stone
	stones [][]int
	libs   [][]int
}

func findGroups(b *goban.Board) *groups {
	n := b.Size
	g := &groups{id: make([]int, n*n)}
	for i := range g.id {
		g.id[i] = -1
	}
	libSeen := make([]int, n*n) // group id + 1 that last counted this liberty
	for start := 0; start < n*n; start++ {
		c := b.Grid[start]
		if c == goban.Empty || g.id[start] >= 0 {
			continue
		}
		gi := len(g.stones)
		stones := []int{start}
		var libs []int
		g.id[start] = gi
		for head := 0; head < len(stones); head++ {
			p := stones[head]
			px, py := p%n, p/n
			for d := 0; d < 4; d++ {
				nx, ny := px+dx[d], py+dy[d]
				if nx < 0 || ny < 0 || nx >= n || ny >= n {
					continue
				}
				q := ny*n + nx
				switch b.Grid[q] {
				case goban.Empty:
					if libSeen[q] != gi+1 {
						libSeen[q] = gi + 1
						libs = append(libs, q)
					}
				case c:
					if g.id[q] < 0 {
						g.id[q] = gi
						stones = append(stones, q)
					}
				}
			}
		}
		g.color = append(g.color, c)
		g.stones = append(g.stones, stones)
		g.libs = append(g.libs, libs)
	}
	return g
}

// scratch is reused across candidate points: mark[i] == stamp means "counted".
type scratch struct {
	mark  []int
	stamp int
}

// scorePoint scores playing (x, y) for me from the groups around it. It returns
// ok=false where Play would refuse the move (suicide); ko is skipped by the caller.
func scorePoint(b *goban.Board, g *groups, sc *scratch, x, y int, me, opp goban.Stone, rescues int, early bool) (int, string, bool) {
	n := b.Size
	if isOwnEye(b, x, y, me) {
		return WeightOwnEye, "fills own eye", true
	}
	idx := y*n + x

	// Distinct neighbouring groups, own and opponent; opponents with this point
	// as their last liberty are captured.
	var own, opps [4]int
	nOwn, nOpp := 0, 0
	for d := 0; d < 4; d++ {
		nx, ny := x+dx[d], y+dy[d]
		if nx < 0 || ny < 0 || nx >= n || ny >= n {
			continue
		}
		gi := g.id[ny*n+nx]
		if gi < 0 {
			continue
		}
		if g.color[gi] == me {
			if !containsInt(own[:nOwn], gi) {
				own[nOwn] = gi
				nOwn++
			}
		} else if !containsInt(opps[:nOpp], gi) {
			opps[nOpp] = gi
			nOpp++
		}
	}
	capturedStones := 0
	var captured [4]int
	nCap := 0
	for i := 0; i < nOpp; i++ {
		if len(g.libs[opps[i]]) == 1 {
			captured[nCap] = opps[i]
			nCap++
			capturedStones += len(g.stones[opps[i]])
		}
	}

	// Liberties of the group the new stone joins: the empty neighbours of the
	// point, the liberties of the joined own groups, and every captured stone
	// that touches the joined group.
	sc.stamp++
	libs := 0
	groupSize := 1
	add := func(q int) {
		if q != idx && sc.mark[q] != sc.stamp {
			sc.mark[q] = sc.stamp
			libs++
		}
	}
	for d := 0; d < 4; d++ {
		nx, ny := x+dx[d], y+dy[d]
		if nx >= 0 && ny >= 0 && nx < n && ny < n && b.Grid[ny*n+nx] == goban.Empty {
			add(ny*n + nx)
		}
	}
	for i := 0; i < nOwn; i++ {
		groupSize += len(g.stones[own[i]])
		for _, q := range g.libs[own[i]] {
			add(q)
		}
	}
	for i := 0; i < nCap; i++ {
		for _, s := range g.stones[captured[i]] {
			sx, sy := s%n, s/n
			for d := 0; d < 4; d++ {
				nx, ny := sx+dx[d], sy+dy[d]
				if nx < 0 || ny < 0 || nx >= n || ny >= n {
					continue
				}
				q := ny*n + nx
				if q == idx || (g.id[q] >= 0 && containsInt(own[:nOwn], g.id[q])) {
					add(s)
					break
				}
			}
		}
	}
	if libs == 0 && capturedStones == 0 {
		return 0, "", false // suicide
	}

	score := 0
	why := "shape"
	if capturedStones > 0 {
		score += capturedStones * WeightCapture
		why = "captures"
	}
	if rescues > 0 && libs >= 2 {
		score += rescues * WeightSave
		if why == "shape" {
			why = "escapes atari"
		}
	}
	if libs == 1 && capturedStones == 0 {
		score += groupSize * WeightSelfAtari
		why = "self-atari"
	}
	l := libs
	if l > 4 {
		l = 4
	}
	score += l * WeightLiberty

	// Opponent groups put in atari by this move, counted once per side they touch
	// (as the earlier version did). A captured group is gone and does not count.
	for d := 0; d < 4; d++ {
		nx, ny := x+dx[d], y+dy[d]
		if nx < 0 || ny < 0 || nx >= n || ny >= n {
			continue
		}
		gi := g.id[ny*n+nx]
		if gi < 0 || g.color[gi] != opp || containsInt(captured[:nCap], gi) {
			continue
		}
		if len(g.libs[gi]) == 2 && libs >= 2 { // this point was one of its two liberties
			score += len(g.stones[gi]) * WeightAtari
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

func containsInt(xs []int, v int) bool {
	for _, x := range xs {
		if x == v {
			return true
		}
	}
	return false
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
