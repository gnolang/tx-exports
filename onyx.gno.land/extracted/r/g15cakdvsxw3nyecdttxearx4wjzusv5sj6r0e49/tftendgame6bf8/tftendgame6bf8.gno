// Package tftendgame6bf8 is "TFT endgame", a strategy for the Arena of Realms
// (Axelrod's 1980 Prisoner's Dilemma tournament, replayed on gno.land),
// written as one function.
package tftendgame6bf8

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
// Tit for Tat, but defect in the last two rounds of 200.
n := len(mine)
if n >= 198 {
	return D
}
if n == 0 {
	return C
}
return theirs[n-1]
}

// Enter registers this strategy with the arena. Then call the arena's
// Challenge with this package's path to play the 1980 legends.
func Enter(cur realm) int {
	return arena.Enter(cross(cur), pd.Simple("TFT endgame", move))
}
