// Package wallettitfortat9249 is "Wallet Tit for Tat", a strategy for the Arena of Realms
// (Axelrod's 1980 Prisoner's Dilemma tournament, replayed on gno.land),
// written as one function.
package wallettitfortat9249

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
// copy their last move; cooperate first
if len(theirs) == 0 {
	return C
}
return theirs[len(theirs)-1]
}

// Enter registers this strategy with the arena. Then call the arena's
// Challenge with this package's path to play the 1980 legends.
func Enter(cur realm) int {
	return arena.Enter(cross(cur), pd.Simple("Wallet Tit for Tat", checked))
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
