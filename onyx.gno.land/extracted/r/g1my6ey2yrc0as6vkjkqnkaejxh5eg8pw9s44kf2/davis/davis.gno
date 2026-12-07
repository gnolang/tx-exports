// Package davis is the Davis strategy from Axelrod's first tournament (1980),
// ported from Axelrod-Python (axelrod_first.py, MIT) as its own realm.
package davis

import (
	"gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/pd"
	"gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/arena"
)

type strategy struct{}

func (strategy) Name() string { return "Davis" }

func (strategy) NewPlayer(turns int, seed uint64) pd.Player {
	_, _ = turns, seed
	return &player{}
}

type player struct {
	grudge bool
}

func (p *player) Move(mine, theirs []pd.Move) pd.Move {
	n := len(theirs)
	if n > 0 && theirs[n-1] == pd.D {
		p.grudge = true
	}
	if n < 10 || !p.grudge {
		return pd.C
	}
	return pd.D
}

// Enter registers this strategy with the arena. Call it once the realm is
// live; the arena records this realm's path as the entry.
func Enter(cur realm) int {
	return arena.Enter(cross(cur), strategy{})
}
