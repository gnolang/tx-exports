// Package bot defines a minimal interface for on-chain Go players and three
// deterministic built-in strategies that run inside the Gno VM. Any realm can
// implement Bot and register it with r/tengen/v3/arena to play step-by-step
// matches under the rules of p/goban.
package bot

import (
	"gno.land/p/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/engine/v2"
	"gno.land/p/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/goban"
)

// Bot picks the next move for color on board b.
// Returning goban.NoPoint means pass. Any other out-of-bounds or illegal point
// is rejected by the arena.
type Bot interface {
	Move(b *goban.Board, color goban.Stone) goban.Point
}

// Reasoner is an optional interface a Bot may implement to return a short
// explanation alongside its move.
type Reasoner interface {
	MoveWithReason(b *goban.Board, color goban.Stone) (goban.Point, string)
}

// Choose asks impl for a move and, when impl also implements Reasoner, its
// short explanation.
func Choose(impl Bot, b *goban.Board, color goban.Stone) (goban.Point, string) {
	if r, ok := impl.(Reasoner); ok {
		return r.MoveWithReason(b, color)
	}
	pt := impl.Move(b, color)
	if pt == goban.NoPoint {
		return goban.NoPoint, "passes"
	}
	return pt, "custom bot"
}

// Tactical wraps p/engine/v2 (captures, atari escape, shape, eye safety).
type Tactical struct{}

func (Tactical) Move(b *goban.Board, color goban.Stone) goban.Point {
	pt, _ := (Tactical{}).MoveWithReason(b, color)
	return pt
}

func (Tactical) MoveWithReason(b *goban.Board, color goban.Stone) (goban.Point, string) {
	if b.IsOver() {
		return goban.NoPoint, "game over"
	}
	board := b
	if b.Turn != color {
		board = b.Clone()
		board.Turn = color
	}
	ch := engine.BestMove(board)
	if ch.Pass {
		return goban.NoPoint, ch.Reason
	}
	return ch.Point, ch.Reason
}

// Hunter is a capture-focused deterministic bot. It prioritises capturing
// opponent stones, putting enemy groups in atari, rescuing its own stones in
// atari, and staying close to enemy stones while avoiding self-atari and its
// own eyes.
type Hunter struct{}

func (Hunter) Move(b *goban.Board, color goban.Stone) goban.Point {
	pt, _ := (Hunter{}).MoveWithReason(b, color)
	return pt
}

func (Hunter) MoveWithReason(b *goban.Board, color goban.Stone) (goban.Point, string) {
	return pickMove(b, color, hunterPolicy)
}

// Center is an influence-focused deterministic bot. It favours Tengen (the
// centre point), star points, central intersections, and open liberties while
// still taking captures, escaping atari, and respecting eye safety.
type Center struct{}

func (Center) Move(b *goban.Board, color goban.Stone) goban.Point {
	pt, _ := (Center{}).MoveWithReason(b, color)
	return pt
}

func (Center) MoveWithReason(b *goban.Board, color goban.Stone) (goban.Point, string) {
	return pickMove(b, color, centerPolicy)
}

type policy struct {
	captureWeight  int
	saveWeight     int
	atariWeight    int
	selfAtari      int
	ownEye         int
	libertyWeight  int
	edgePenalty    int
	secondLine     int
	centerScale    int
	starBonus      int
	tengenBonus    int
	contactOpp     int
	nearOwn        int
	nearLast       int
	passBelow      int
	defaultReason  string
	preferPressure bool
}

var (
	hunterPolicy = policy{
		captureWeight:  220,
		saveWeight:     95,
		atariWeight:    85,
		selfAtari:      -95,
		ownEye:         -400,
		libertyWeight:  2,
		edgePenalty:    -20,
		secondLine:     -6,
		centerScale:    2,
		starBonus:      4,
		tengenBonus:    6,
		contactOpp:     22,
		nearOwn:        2,
		nearLast:       10,
		passBelow:      -35,
		defaultReason:  "presses fight",
		preferPressure: true,
	}

	centerPolicy = policy{
		captureWeight: 115,
		saveWeight:    80,
		atariWeight:   24,
		selfAtari:     -90,
		ownEye:        -400,
		libertyWeight: 6,
		edgePenalty:   -32,
		secondLine:    -14,
		centerScale:   10,
		starBonus:     14,
		tengenBonus:   28,
		contactOpp:    4,
		nearOwn:       8,
		nearLast:      4,
		passBelow:     -35,
		defaultReason: "central influence",
	}
)

type candidate struct {
	x, y  int
	score int
	why   string
}

type groups struct {
	id     []int
	color  []goban.Stone
	stones [][]int
	libs   [][]int
}

type scratch struct {
	mark  []int
	stamp int
}

var (
	dx  = [4]int{1, -1, 0, 0}
	dy  = [4]int{0, 0, 1, -1}
	ddx = [4]int{1, 1, -1, -1}
	ddy = [4]int{1, -1, 1, -1}
)

func pickMove(b *goban.Board, color goban.Stone, p policy) (goban.Point, string) {
	if b.IsOver() {
		return goban.NoPoint, "game over"
	}
	board := b
	if b.Turn != color {
		board = b.Clone()
		board.Turn = color
	}
	me := color
	opp := me.Opponent()
	n := board.Size
	g := findGroups(board)

	inAtari := make([]int, n*n)
	for gi := range g.stones {
		if g.color[gi] == me && len(g.libs[gi]) == 1 {
			inAtari[g.libs[gi][0]] += len(g.stones[gi])
		}
	}

	starMap := make([]bool, n*n)
	for _, sp := range goban.StarPoints(n) {
		starMap[sp.Y*n+sp.X] = true
	}
	center := n / 2

	sc := &scratch{mark: make([]int, n*n)}
	var cands []candidate
	for y := 0; y < n; y++ {
		for x := 0; x < n; x++ {
			idx := y*n + x
			if board.Grid[idx] != goban.Empty {
				continue
			}
			if board.KoPoint.X == x && board.KoPoint.Y == y {
				continue
			}
			s, why, ok := evalPoint(board, g, sc, x, y, me, opp, inAtari[idx], starMap[idx], center, p)
			if !ok {
				continue
			}
			tb := int((board.Hash ^ uint64(idx)*0x9e3779b97f4a7c15) >> 61)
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
		if board.IsLegal(c.x, c.y) {
			raw := c.score / 8
			if raw < p.passBelow {
				return goban.NoPoint, "only own eyes or self-atari left"
			}
			return goban.Point{X: c.x, Y: c.y}, c.why
		}
		cands = append(cands[:top], cands[top+1:]...)
	}
	return goban.NoPoint, "no legal move"
}

func evalPoint(b *goban.Board, g *groups, sc *scratch, x, y int, me, opp goban.Stone, rescues int, isStar bool, center int, p policy) (int, string, bool) {
	n := b.Size
	if isOwnEye(b, x, y, me) {
		return p.ownEye, "fills own eye", true
	}
	idx := y*n + x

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
	why := p.defaultReason
	if capturedStones > 0 {
		score += capturedStones * p.captureWeight
		why = "greedy capture"
	}
	if rescues > 0 && libs >= 2 {
		score += rescues * p.saveWeight
		if why == p.defaultReason {
			why = "escapes atari"
		}
	}
	if libs == 1 && capturedStones == 0 {
		score += groupSize * p.selfAtari
		why = "self-atari"
	}

	l := libs
	if l > 4 {
		l = 4
	}
	score += l * p.libertyWeight

	// Opponent groups pressured into atari.
	for i := 0; i < nOpp; i++ {
		gi := opps[i]
		if containsInt(captured[:nCap], gi) {
			continue
		}
		if len(g.libs[gi]) == 2 && libs >= 2 {
			score += len(g.stones[gi]) * p.atariWeight
			if why == p.defaultReason {
				why = "puts opponent in atari"
			}
		} else if p.preferPressure && len(g.libs[gi]) == 3 && libs >= 2 {
			score += len(g.stones[gi]) * (p.atariWeight / 4)
		}
	}

	// Contact and shape preferences.
	if nOpp > 0 && libs >= 2 {
		score += nOpp * p.contactOpp
	}
	if nOwn == 1 && libs >= 2 {
		score += p.nearOwn
	}

	// Board geometry: center distance, star points, edge penalties.
	last := n - 1
	line := minInt(minInt(x, y), minInt(last-x, last-y)) + 1
	if line == 1 {
		score += p.edgePenalty
	} else if line == 2 {
		score += p.secondLine
	}

	distCenter := absInt(x-center) + absInt(y-center)
	maxDist := center * 2
	if maxDist > distCenter {
		score += (maxDist - distCenter) * p.centerScale
	}
	if x == center && y == center {
		score += p.tengenBonus
		if why == p.defaultReason && b.MoveCount() < 4 {
			why = "takes tengen"
		}
	} else if isStar && b.MoveCount() < n*2 {
		score += p.starBonus
		if why == p.defaultReason {
			why = "star point influence"
		}
	}

	if b.HasLastMove && !b.LastMove.Pass {
		lx, ly := b.LastMove.Point.X, b.LastMove.Point.Y
		if absInt(lx-x)+absInt(ly-y) <= 2 {
			score += p.nearLast
		}
	}
	return score, why, true
}

func findGroups(b *goban.Board) *groups {
	n := b.Size
	g := &groups{id: make([]int, n*n)}
	for i := range g.id {
		g.id[i] = -1
	}
	libSeen := make([]int, n*n)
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

func containsInt(xs []int, v int) bool {
	for _, x := range xs {
		if x == v {
			return true
		}
	}
	return false
}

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
