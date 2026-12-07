// Package latebetrayerdrd5bd is "Late Betrayer DR", a strategy for the Arena of Realms
// (Axelrod's 1980 Prisoner's Dilemma tournament, replayed on gno.land),
// written as one function.
package latebetrayerdrd5bd

import (
	"gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/pd"
	"gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/arena"
	"gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/second"
)

// C and D are the two moves: cooperate and defect.
const (
	C = pd.C
	D = pd.D
)

type strategy struct{}

func (strategy) Name() string { return "Late Betrayer DR" }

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
n := len(theirs)
// Tit for Tat, but betray on the last two moves of the 200
if n >= 198 {
  return D
}
if n > 0 && theirs[n-1] == D {
  if pd.Choose(r, 0.2) == C { return C }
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

// Enter registers this strategy with the arena and with the open round. Then
// call the arena's Challenge with this package's path to play the 1980
// legends; after that it plays in the next open round against every entrant.
func Enter(cur realm) int {
	s := strategy{}
	second.Enter(cross(cur), s)
	return arena.Enter(cross(cur), s)
}
