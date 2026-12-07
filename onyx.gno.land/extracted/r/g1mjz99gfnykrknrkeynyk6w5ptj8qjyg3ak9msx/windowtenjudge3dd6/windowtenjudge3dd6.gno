// Package windowtenjudge3dd6 is "Window Ten Judge", a strategy for the Arena of Realms
// (Axelrod's 1980 Prisoner's Dilemma tournament, replayed on gno.land),
// written as one function.
package windowtenjudge3dd6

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

func (strategy) Name() string { return "Window Ten Judge" }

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
if n < 3 {
	return C
}
bad := 0
start := n - 10
if start < 0 {
	start = 0
}
for i := start; i < n; i++ {
	if theirs[i] == D {
		bad++
	}
}
if bad >= 3 {
	return D
}
if n == 199 {
	return D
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

// Enter registers this strategy with the arena and with the open league. Then
// call the arena's Challenge with this package's path to play the 1980
// legends; after that it joins the open league and plays every program there.
func Enter(cur realm) int {
	s := strategy{}
	second.Enter(cross(cur), s)
	return arena.Enter(cross(cur), s)
}
