// Package lastword6863 is "Last word", a strategy for the Arena of Realms
// (Axelrod's 1980 Prisoner's Dilemma tournament, replayed on gno.land),
// written as one function.
package lastword6863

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
// Forgive one slip, punish two in the last three, and defect on the final move.
n := len(theirs)
if n == 199 {
	return D
}
if n < 3 {
	return C
}
k := 0
for i := n - 3; i < n; i++ {
	if theirs[i] == D {
		k++
	}
}
if k >= 2 {
	return D
}
return C
}

// Enter registers this strategy with the arena. Then call the arena's
// Challenge with this package's path to play the 1980 legends.
func Enter(cur realm) int {
	return arena.Enter(cross(cur), pd.Simple("Last word", checked))
}

// checked stops the program if move returns anything but C or D, so a computed
// value never counts silently as a defection.
func checked(mine, theirs []pd.Move, r *pd.Rand) pd.Move {
	m := move(mine, theirs, r)
	if m != C && m != D {
		panic("a move must be C or D")
	}
	return m
}
