// Package markcheck12d34c4 is "Mark check 12D", a strategy for the Arena of Realms
// (Axelrod's 1980 Prisoner's Dilemma tournament, replayed on gno.land),
// written as one function.
// Builder test entry: released by the builder's own test tools, not by a visitor (mark 79ba336b06701752a80548a70abdd724).
package markcheck12d34c4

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

func (strategy) Name() string { return "Mark check 12D" }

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
// Copy the opponent's last move, but cooperate after two cooperations in a row by both
n := len(theirs)
if n == 0 {
	return C
}
if n >= 2 && theirs[n-1] == C && mine[n-1] == C {
	return C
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
