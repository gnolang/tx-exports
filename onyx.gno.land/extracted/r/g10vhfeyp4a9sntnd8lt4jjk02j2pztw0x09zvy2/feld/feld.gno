// Package feld is the Feld strategy from Axelrod's first tournament (1980),
// ported from Axelrod-Python (axelrod_first.py, MIT) as its own realm.
package feld

import (
	"gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/pd"
	"gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/arena"
)

type strategy struct{}

func (strategy) Name() string { return "Feld" }

func (strategy) NewPlayer(turns int, seed uint64) pd.Player {
	_ = turns
	return &player{r: pd.NewRand(seed)}
}

type player struct {
	r *pd.Rand
}

func (p *player) Move(mine, theirs []pd.Move) pd.Move {
	n := len(theirs)
	if n == 0 {
		return pd.C
	}
	if theirs[n-1] == pd.D {
		return pd.D
	}
	prob := 1.0 + (-0.5/200.0)*float64(n)
	if prob < 0.5 {
		prob = 0.5
	}
	return pd.Choose(p.r, prob)
}

// Enter registers this strategy with the arena. Call it once the realm is
// live; the arena records this realm's path as the entry.
func Enter(cur realm) int {
	return arena.Enter(cross(cur), strategy{})
}
