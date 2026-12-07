// Package steinrapoport is the Stein and Rapoport strategy from Axelrod's first tournament (1980),
// ported from Axelrod-Python (axelrod_first.py, MIT) as its own realm.
package steinrapoport

import (
	"gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/pd"
	"gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/arena"
)

type strategy struct{}

func (strategy) Name() string { return "Stein and Rapoport" }

func (strategy) NewPlayer(turns int, seed uint64) pd.Player {
	_ = seed
	return &player{turns: turns}
}

type player struct {
	turns  int
	random bool
}

func (p *player) Move(mine, theirs []pd.Move) pd.Move {
	n := len(theirs)
	round := n + 1
	var m pd.Move
	switch {
	case round < 5:
		m = pd.C
	case round < 15:
		m = theirs[n-1]
	default:
		if round%15 == 0 {
			c := pd.Count(theirs, pd.C)
			p.random = pd.LooksRandom(c, n-c)
		}
		if p.random {
			m = pd.D
		} else {
			m = theirs[n-1]
		}
	}
	if n >= p.turns-2 {
		return pd.D // defects on the last two moves
	}
	return m
}

// Enter registers this strategy with the arena. Call it once the realm is
// live; the arena records this realm's path as the entry.
func Enter(cur realm) int {
	return arena.Enter(cross(cur), strategy{})
}
