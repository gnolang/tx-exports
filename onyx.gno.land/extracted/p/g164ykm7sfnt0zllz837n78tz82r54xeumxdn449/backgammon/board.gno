// Package backgammon is a complete backgammon rules engine for Gno: the
// position, legal move generation (bar entry, hitting, bearing off, the rule
// that a player must use as many dice as possible and the larger die when only
// one can be played), move notation, game results, dice from a seed and a
// small heuristic bot. It holds no state, so any realm can import it.
package backgammon

// Color is a side. White moves from its 24-point toward its 1-point, Black
// does the same in its own numbering.
type Color int8

const (
	White Color = 1
	Black Color = -1
)

// Opponent returns the other side.
func (c Color) Opponent() Color { return -c }

func (c Color) String() string {
	if c == White {
		return "White"
	}
	if c == Black {
		return "Black"
	}
	return "nobody"
}

// side is the index of c in the Bar and Off arrays.
func side(c Color) int {
	if c == White {
		return 0
	}
	return 1
}

const (
	// BarPoint is the "from" of a move that enters a checker from the bar.
	BarPoint = 25
	// OffPoint is the "to" of a move that bears a checker off.
	OffPoint = 0
	// Checkers is the number of checkers each side has.
	Checkers = 15
)

// Position is a backgammon position. Points[i] holds absolute point i+1,
// numbered from White's side: a positive count is White checkers, a negative
// count is Black checkers. White's point p is absolute p, Black's point p is
// absolute 25-p.
type Position struct {
	Points [24]int8
	Bar    [2]int8 // [0] White, [1] Black
	Off    [2]int8 // [0] White, [1] Black
}

// NewPosition returns the standard starting position.
func NewPosition() Position {
	var pos Position
	set := func(c Color, p, n int) {
		pos.Points[idx(c, p)] = int8(n) * int8(c)
	}
	for _, c := range []Color{White, Black} {
		set(c, 24, 2)
		set(c, 13, 5)
		set(c, 8, 3)
		set(c, 6, 5)
	}
	return pos
}

// idx maps a point in c's own numbering (1..24) to the Points index.
func idx(c Color, p int) int {
	if c == White {
		return p - 1
	}
	return 24 - p
}

// Own returns how many of c's checkers stand on c's point p (1..24).
func (pos *Position) Own(c Color, p int) int {
	v := int(pos.Points[idx(c, p)]) * int(c)
	if v > 0 {
		return v
	}
	return 0
}

// Opp returns how many of c's opponent's checkers stand on c's point p.
func (pos *Position) Opp(c Color, p int) int {
	v := -int(pos.Points[idx(c, p)]) * int(c)
	if v > 0 {
		return v
	}
	return 0
}

// OnBar returns how many of c's checkers are on the bar.
func (pos *Position) OnBar(c Color) int { return int(pos.Bar[side(c)]) }

// BorneOff returns how many of c's checkers are off the board.
func (pos *Position) BorneOff(c Color) int { return int(pos.Off[side(c)]) }

// Pips returns c's pip count: the total distance c's checkers still travel.
func (pos *Position) Pips(c Color) int {
	n := pos.OnBar(c) * 25
	for p := 1; p <= 24; p++ {
		n += pos.Own(c, p) * p
	}
	return n
}

// AllHome reports whether every checker c still has is in c's home board.
func (pos *Position) AllHome(c Color) bool {
	if pos.OnBar(c) > 0 {
		return false
	}
	for p := 7; p <= 24; p++ {
		if pos.Own(c, p) > 0 {
			return false
		}
	}
	return true
}

// Winner returns the side that has borne off all its checkers, or 0.
func (pos *Position) Winner() Color {
	if pos.BorneOff(White) == Checkers {
		return White
	}
	if pos.BorneOff(Black) == Checkers {
		return Black
	}
	return 0
}

// Result values: how many points a finished game is worth.
const (
	Single     = 1
	Gammon     = 2
	Backgammon = 3
)

// ResultFor returns how many points winner w scores: 3 for a backgammon (the
// loser has borne off nothing and still has a checker on the bar or in w's home
// board), 2 for a gammon (the loser has borne off nothing), otherwise 1.
func (pos *Position) ResultFor(w Color) int {
	l := w.Opponent()
	if pos.BorneOff(l) > 0 {
		return Single
	}
	if pos.OnBar(l) > 0 {
		return Backgammon
	}
	// w's home board is l's points 19..24
	for p := 19; p <= 24; p++ {
		if pos.Own(l, p) > 0 {
			return Backgammon
		}
	}
	return Gammon
}

// Valid checks that the position holds exactly 15 checkers a side and no
// point holds both colours (impossible by construction).
func (pos *Position) Valid() bool {
	for _, c := range []Color{White, Black} {
		n := pos.OnBar(c) + pos.BorneOff(c)
		for p := 1; p <= 24; p++ {
			n += pos.Own(c, p)
		}
		if n != Checkers {
			return false
		}
	}
	return true
}

// Key is a compact string that identifies the position, used to compare
// positions and to deduplicate plays.
func (pos *Position) Key() string {
	b := make([]byte, 28)
	for i := 0; i < 24; i++ {
		b[i] = byte(int(pos.Points[i]) + 64)
	}
	b[24] = byte(pos.Bar[0] + 64)
	b[25] = byte(pos.Bar[1] + 64)
	b[26] = byte(pos.Off[0] + 64)
	b[27] = byte(pos.Off[1] + 64)
	return string(b)
}

// Step checks one checker move for c: from c's point from (or BarPoint) with
// one die. It returns the destination (OffPoint when bearing off).
func (pos *Position) Step(c Color, from, die int) (int, bool) {
	if die < 1 || die > 6 {
		return 0, false
	}
	s := side(c)
	if from == BarPoint {
		if pos.Bar[s] == 0 {
			return 0, false
		}
	} else {
		if pos.Bar[s] > 0 || from < 1 || from > 24 || int(pos.Points[idx(c, from)])*int(c) <= 0 {
			return 0, false
		}
	}
	to := from - die
	if to >= 1 {
		if int(pos.Points[idx(c, to)])*int(c) <= -2 {
			return 0, false // two or more opponent checkers
		}
		return to, true
	}
	// bearing off: every checker must be home
	if to == 0 {
		if !pos.AllHome(c) {
			return 0, false
		}
		return OffPoint, true
	}
	// a die larger than needed bears off only from the highest occupied point;
	// no checker above from also means every checker is home
	for p := from + 1; p <= 24; p++ {
		if int(pos.Points[idx(c, p)])*int(c) > 0 {
			return 0, false
		}
	}
	return OffPoint, true
}

// apply moves one of c's checkers and reports whether it hit a blot.
// The move must have been checked with Step.
func (pos *Position) apply(c Color, from, to int) bool {
	s := side(c)
	if from == BarPoint {
		pos.Bar[s]--
	} else {
		pos.Points[idx(c, from)] -= int8(c)
	}
	if to == OffPoint {
		pos.Off[s]++
		return false
	}
	i := idx(c, to)
	hit := false
	if pos.Points[i] == -int8(c) {
		pos.Points[i] = 0
		pos.Bar[1-s]++
		hit = true
	}
	pos.Points[i] += int8(c)
	return hit
}
