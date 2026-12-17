package backgammon

import "errors"

// Move is one checker move, in the mover's own numbering: From is 1..24 or
// BarPoint, To is 1..24 or OffPoint. Die is the die it used and Hit tells
// whether it sent an opponent checker to the bar. Parse leaves Die and Hit
// empty; ApplyPlay fills them in.
type Move struct {
	From int
	To   int
	Die  int
	Hit  bool
}

// Play is a whole turn: the moves in order and the position they lead to.
type Play struct {
	Moves  []Move
	Result Position
}

// Dice returns the dice a turn uses: four of a kind for doubles.
func Dice(d1, d2 int) []int {
	if d1 == d2 {
		return []int{d1, d1, d1, d1}
	}
	return []int{d1, d2}
}

// seenKey identifies a kept play: its end position, plus the die for
// one-move plays (the larger-die rule may need either version).
type seenKey struct {
	pos Position
	die int
}

// triedKey identifies an explored search state.
type triedKey struct {
	pos       Position
	left, die int
}

type collector struct {
	best  int
	plays []Play
	seen  map[seenKey]bool  // plays already kept
	tried map[triedKey]bool // (position, dice left) already explored
}

func (col *collector) add(moves []Move, pos Position) {
	n := len(moves)
	if n < col.best {
		return
	}
	if n > col.best {
		col.best = n
		col.plays = nil
		col.seen = map[seenKey]bool{}
	}
	k := seenKey{pos: pos}
	if n == 1 {
		k.die = moves[0].Die
	}
	if col.seen[k] {
		return
	}
	col.seen[k] = true
	cp := make([]Move, n)
	copy(cp, moves)
	col.plays = append(col.plays, Play{Moves: cp, Result: pos})
}

func (col *collector) walk(pos Position, c Color, dice []int, moves []Move) {
	if len(dice) == 0 {
		col.add(moves, pos)
		return
	}
	if len(moves) > 0 {
		// the same position with the same dice left leads to the same plays
		key := triedKey{pos: pos, left: len(dice), die: dice[0]}
		if col.tried[key] {
			return
		}
		col.tried[key] = true
	}

	d := dice[0]
	moved := false
	s := side(c)
	var froms []int
	if pos.Bar[s] > 0 {
		froms = []int{BarPoint}
	} else {
		for p := 24; p >= 1; p-- {
			i := p - 1
			if c == Black {
				i = 24 - p
			}
			if int(pos.Points[i])*int(c) > 0 {
				froms = append(froms, p)
			}
		}
	}
	for _, from := range froms {
		to, ok := pos.Step(c, from, d)
		if !ok {
			continue
		}
		moved = true
		next := pos
		hit := next.apply(c, from, to)
		col.walk(next, c, dice[1:], append(moves, Move{From: from, To: to, Die: d, Hit: hit}))
	}
	if !moved {
		col.add(moves, pos)
	}
}

// LegalPlays returns every legal way for c to play dice d1 and d2, one play
// per distinct resulting position. All plays use the same, largest possible
// number of dice; when only one die of a non-double can be used, the larger
// one must be played if it can be. If no checker can move the result holds a
// single empty play that leaves the position unchanged.
func LegalPlays(pos Position, c Color, d1, d2 int) []Play {
	col := &collector{best: -1, seen: map[seenKey]bool{}, tried: map[triedKey]bool{}}
	col.walk(pos, c, Dice(d1, d2), nil)
	if d1 != d2 {
		col.walk(pos, c, []int{d2, d1}, nil)
	}
	if col.best == 1 && d1 != d2 {
		hi := d1
		if d2 > hi {
			hi = d2
		}
		var big []Play
		for _, p := range col.plays {
			if p.Moves[0].Die == hi {
				big = append(big, p)
			}
		}
		if len(big) > 0 {
			col.plays = big
		}
		seen := map[Position]bool{}
		var uniq []Play
		for _, p := range col.plays {
			if !seen[p.Result] {
				seen[p.Result] = true
				uniq = append(uniq, p)
			}
		}
		col.plays = uniq
	}
	return col.plays
}

// CanMove reports whether c has any legal move with the dice: if any single
// checker can move with either die, the turn is not a pass.
func CanMove(pos Position, c Color, d1, d2 int) bool {
	for _, d := range []int{d1, d2} {
		if pos.OnBar(c) > 0 {
			if _, ok := pos.Step(c, BarPoint, d); ok {
				return true
			}
			continue
		}
		for p := 1; p <= 24; p++ {
			if _, ok := pos.Step(c, p, d); ok {
				return true
			}
		}
	}
	return false
}

// ErrIllegal is returned for a play that the rules do not allow.
var ErrIllegal = errors.New("illegal play")

// ApplyPlay checks that moves, played in the given order, are a legal full
// turn for c with dice d1 and d2, and returns the play with each move's die
// and hit filled in. An empty moves slice is legal only when no checker can
// move at all.
func ApplyPlay(pos Position, c Color, d1, d2 int, moves []Move) (Play, error) {
	legal := LegalPlays(pos, c, d1, d2)
	need := len(legal[0].Moves)
	if len(moves) != need {
		if need == 0 {
			return Play{}, errors.New("illegal play: no checker can move, send an empty play to pass")
		}
		return Play{}, errors.New("illegal play: you must move " + itoa(need) + " checker(s) with these dice")
	}
	ok := map[Position]bool{}
	for _, p := range legal {
		ok[p.Result] = true
	}
	// Try the order given first, then every other order: a player may list
	// "1/off 3/off" when only "3/off 1/off" can be played in sequence.
	order := make([]int, len(moves))
	for i := range order {
		order[i] = i
	}
	for {
		seq := make([]Move, len(moves))
		for i, j := range order {
			seq[i] = moves[j]
		}
		out := make([]Move, len(seq))
		if res, found := match(pos, c, Dice(d1, d2), seq, out, ok); found {
			return Play{Moves: out, Result: res}, nil
		}
		if !nextPerm(order) {
			return Play{}, ErrIllegal
		}
	}
}

// nextPerm advances a to the next permutation in lexicographic order.
func nextPerm(a []int) bool {
	i := len(a) - 2
	for i >= 0 && a[i] >= a[i+1] {
		i--
	}
	if i < 0 {
		return false
	}
	j := len(a) - 1
	for a[j] <= a[i] {
		j--
	}
	a[i], a[j] = a[j], a[i]
	for l, r := i+1, len(a)-1; l < r; l, r = l+1, r-1 {
		a[l], a[r] = a[r], a[l]
	}
	return true
}

// match assigns a free die to each move in order and checks the end position.
func match(pos Position, c Color, dice []int, moves []Move, out []Move, ok map[Position]bool) (Position, bool) {
	i := len(out) - len(moves)
	if len(moves) == 0 {
		if ok[pos] {
			return pos, true
		}
		return pos, false
	}
	m := moves[0]
	tried := map[int]bool{}
	for j, d := range dice {
		if tried[d] {
			continue
		}
		tried[d] = true
		to, legal := pos.Step(c, m.From, d)
		if !legal || to != m.To {
			continue
		}
		next := pos
		hit := next.apply(c, m.From, to)
		rest := make([]int, 0, len(dice)-1)
		rest = append(rest, dice[:j]...)
		rest = append(rest, dice[j+1:]...)
		out[i] = Move{From: m.From, To: to, Die: d, Hit: hit}
		if res, found := match(next, c, rest, moves[1:], out, ok); found {
			return res, true
		}
	}
	return pos, false
}

func itoa(n int) string {
	if n == 0 {
		return "0"
	}
	neg := n < 0
	if neg {
		n = -n
	}
	var b []byte
	for n > 0 {
		b = append([]byte{byte('0' + n%10)}, b...)
		n /= 10
	}
	if neg {
		return "-" + string(b)
	}
	return string(b)
}
