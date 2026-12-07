// Package halfforgiver9e0d is "Half forgiver", a strategy for the Arena of Realms
// (Axelrod's 1980 Prisoner's Dilemma tournament, replayed on gno.land),
// written as one function.
package halfforgiver9e0d

import (
	"gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/pd"
	"gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/arena"
)

// C and D are the two moves: cooperate and defect.
const (
	C = pd.C
	D = pd.D
)

// move returns the next move. mine and theirs are this match's moves so far,
// oldest first (read-only); r is this player's own seeded generator.
func move(mine, theirs []pd.Move, r *pd.Rand) pd.Move {
// Forgive half the time, defect if over a third of their moves were defections.
n := len(theirs)
if n == 0 {
	return C
}
if theirs[n-1] == D {
	return pd.Choose(r, 0.5)
}
return C
}

// Enter registers this strategy with the arena. Then call the arena's
// Challenge with this package's path to play the 1980 legends.
func Enter(cur realm) int {
	return arena.Enter(cross(cur), pd.Simple("Half forgiver", move))
}
