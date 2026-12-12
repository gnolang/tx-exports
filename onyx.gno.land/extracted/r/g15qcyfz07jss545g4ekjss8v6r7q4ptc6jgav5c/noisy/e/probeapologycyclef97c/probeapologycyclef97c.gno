// Package probeapologycyclef97c is the builder's re-entry, in the noisy world, of gno.land/r/g1tx7fcxhhgslhpqezqrmyye0hsw5hc95p7w7n05/probeapologycyclef97c:
// the same code, entering gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/noisy/league. It is "Probe Apology Cycle", a strategy for the Arena of Realms
// (Axelrod's 1980 Prisoner's Dilemma tournament, replayed on gno.land),
// written as one function.
package probeapologycyclef97c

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

func (strategy) Name() string { return "Probe Apology Cycle" }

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
// Opens with D; after an early retaliation apologizes twice and copies, otherwise defects every third move after round ten.
n := len(theirs)
if n == 0 {
	return D
}
firstTen := n
if firstTen > 10 {
	firstTen = 10
}
retaliated := -1
for i := 0; i < firstTen; i++ {
	if theirs[i] == D {
		retaliated = i
		break
	}
}
if retaliated >= 0 {
	if n == retaliated+1 || n == retaliated+2 {
		return C
	}
	return theirs[n-1]
}
if n >= 10 && (n-10)%3 == 0 {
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

// Enter puts this strategy in the queue of the noisy league.
func Enter(cur realm) int {
	return league.Enter(cross(cur), strategy{})
}
