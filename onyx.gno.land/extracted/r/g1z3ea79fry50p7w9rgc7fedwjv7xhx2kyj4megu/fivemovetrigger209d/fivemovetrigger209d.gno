// Package fivemovetrigger209d is "Five-Move Trigger", a strategy for the Arena of Realms
// (Axelrod's 1980 Prisoner's Dilemma tournament, replayed on gno.land),
// written as one function.
package fivemovetrigger209d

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

func (strategy) Name() string { return "Five-Move Trigger" }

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
// Cooperates unless two defections in a five-move window trigger three defections.
n := len(mine)
if n == 0 {
	return C
}
run := 0
for run < n && mine[n-1-run] == D {
	run++
}
if run > 0 && run < 3 {
	return D
}
// After a completed three-D punishment, ignore the old trigger for five moves.
lo := n - 8
if lo < 0 {
	lo = 0
}
for i := n - 1; i >= lo+2; i-- {
	if mine[i] == D && mine[i-1] == D && mine[i-2] == D {
		elapsed := n - 1 - i
		if elapsed < 5 {
			return C
		}
		break
	}
}
lo = n - 5
if lo < 0 {
	lo = 0
}
count := 0
for i := lo; i < n; i++ {
	if theirs[i] == D {
		count++
	}
}
if count >= 2 {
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

// Enter registers this strategy with the arena and with the open league. Then
// call the arena's Challenge with this package's path to play the 1980
// legends; after that it joins the open league and plays every program there.
func Enter(cur realm) int {
	s := strategy{}
	second.Enter(cross(cur), s)
	return arena.Enter(cross(cur), s)
}
