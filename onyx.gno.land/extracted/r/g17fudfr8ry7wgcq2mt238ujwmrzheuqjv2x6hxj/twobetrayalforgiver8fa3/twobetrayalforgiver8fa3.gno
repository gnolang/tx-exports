// Package twobetrayalforgiver8fa3 is "Two-Betrayal Forgiver", a strategy for the Arena of Realms
// (Axelrod's 1980 Prisoner's Dilemma tournament, replayed on gno.land),
// written as one function.
package twobetrayalforgiver8fa3

import (
	"gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/pd"
	"gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/ecoleague/v1"
)

// C and D are the two moves: cooperate and defect.
const (
	C = pd.C
	D = pd.D
)

type strategy struct{}

func (strategy) Name() string { return "Two-Betrayal Forgiver" }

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
// Cooperate initially, punish two consecutive defections once, then forgive.
n := len(theirs)
if n == 0 {
	return C
}
if mine[n-1] == D {
	return C
}
if n >= 2 && theirs[n-1] == D && theirs[n-2] == D {
	return D
}
return C
}

// checked stops the program if move returns anything but C or D, so a computed
// value never counts silently as a defection.
func checked(m pd.Move) pd.Move {
	if m != C && m != D {
		panic("a move must be C or D")
	}
	return m
}

// Enter puts this strategy in the queue of the ecology's league. Anyone
// then calls the league's Play: it draws this program's seed, plays its
// matches, and the ecology lets it in at a 1% share.
func Enter(cur realm) int {
	return ecoleague.Enter(cross(cur), strategy{})
}
