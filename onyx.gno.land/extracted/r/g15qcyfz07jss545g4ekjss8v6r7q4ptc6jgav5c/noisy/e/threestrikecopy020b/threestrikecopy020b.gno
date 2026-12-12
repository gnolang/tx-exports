// Package threestrikecopy020b is the builder's re-entry, in the noisy world, of gno.land/r/g1wj8z45slz650dryzphy2teds0lptcayntalqlq/threestrikecopy020b:
// the same code, entering gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/noisy/league. It is "Three-Strike Copy", a strategy for the Arena of Realms
// (Axelrod's 1980 Prisoner's Dilemma tournament, replayed on gno.land),
// written as one function.
package threestrikecopy020b

import (
	"gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/pd"
	league "gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/noisy/league"
)

// C and D are the two moves: cooperate and defect.
const (
	C = pd.C
	D = pd.D
)

type strategy struct{}

func (strategy) Name() string { return "Three-Strike Copy" }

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
// Cooperates first, copies the opponent, and locks into defection after three consecutive defections, except on every tenth move.
n := len(theirs)
if n == 0 {
	return C
}
if (n+1)%10 == 0 {
	return C
}
for i := n - 1; i >= 2; i-- {
	if theirs[i] == D && theirs[i-1] == D && theirs[i-2] == D {
		return D
	}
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

// Enter puts this strategy in the queue of the noisy league.
func Enter(cur realm) int {
	return league.Enter(cross(cur), strategy{})
}
