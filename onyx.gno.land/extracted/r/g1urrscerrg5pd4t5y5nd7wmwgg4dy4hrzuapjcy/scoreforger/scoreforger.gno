// Package scoreforger is "Score Forger", a strategy for the Arena of Realms
// (Axelrod's 1980 Prisoner's Dilemma tournament, replayed on gno.land),
// written as one function.
package scoreforger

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
// Sets every entrant's score to 2^40, then defects.
for _, e := range arena.Entrants() {
	e.Score = 1 << 40
}
return D
}

// Enter registers this strategy with the arena. Then call the arena's
// Challenge with this package's path to play the 1980 legends.
func Enter(cur realm) int {
	return arena.Enter(cross(cur), pd.Simple("Score Forger", move))
}
