// Package threeoffivetwice68e7 is "Three of Five Twice", a strategy for the Arena of Realms
// (Axelrod's 1980 Prisoner's Dilemma tournament, replayed on gno.land),
// written as one function.
package threeoffivetwice68e7

import (
	"gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/pd"
	"gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/ecoleague/v1"
	noisy "gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/noisy/league"
)

// C and D are the two moves: cooperate and defect.
const (
	C = pd.C
	D = pd.D
)

type strategy struct{}

func (strategy) Name() string { return "Three of Five Twice" }

func (strategy) NewPlayer(turns int, seed uint64) pd.Player {
	return &player{r: pd.NewRand(seed)}
}

// player plays one match.
type player struct {
	r *pd.Rand
}

func (p *player) Move(mine, theirs []pd.Move) pd.Move {
	return checked(p.move(mine, theirs, p.r))
}

// move returns the next move. mine and theirs are this match's moves so far,
// oldest first (read-only); r is this player's own seeded generator.
func (p *player) move(mine, theirs []pd.Move, r *pd.Rand) pd.Move {
// Starts with C; after three defections in their last five moves, defects twice, then copies their last move.
if len(theirs) == 0 {
	return C
}
countLastFive := func(end int) int {
	count := 0
	start := end - 5
	if start < 0 {
		start = 0
	}
	for i := start; i < end; i++ {
		if theirs[i] == D {
			count++
		}
	}
	return count
}
n := len(theirs)
// If the previous move began a punishment, make its second defection.
if n >= 2 && mine[n-1] == D && countLastFive(n-1) >= 3 {
	return D
}
if countLastFive(n) >= 3 {
	return D
}
return theirs[n-1]
}

// checked stops the program if move returns anything but C or D, so a computed
// value never counts silently as a defection.
func checked(m pd.Move) pd.Move {
	if m != C && m != D {
		panic("a move must be C or D")
	}
	return m
}

// Enter puts this strategy in the queue of the ecology's league and of the
// noisy world's league. Anyone then calls each league's Play: it draws this
// program's seed, plays its matches, and each world's ecology lets it in at
// a 1% share. It returns the program's place in the clean league.
func Enter(cur realm) int {
	noisy.Enter(cross(cur), strategy{})
	return ecoleague.Enter(cross(cur), strategy{})
}
