// Package shubik is the Shubik strategy from Axelrod's first tournament (1980),
// ported from Axelrod-Python (axelrod_first.py, MIT) as its own realm.
package shubik

import (
	"gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/pd"
	"gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/arena"
)

type strategy struct{}

func (strategy) Name() string { return "Shubik" }

func (strategy) NewPlayer(turns int, seed uint64) pd.Player {
	_, _ = turns, seed
	return &player{}
}

type player struct {
	retaliating    bool
	retLen, retRem int
}

func (p *player) Move(mine, theirs []pd.Move) pd.Move {
	n := len(theirs)
	if n == 0 {
		return pd.C
	}
	if p.retaliating {
		p.dec()
		return pd.D
	}
	if theirs[n-1] == pd.D && mine[n-1] == pd.C {
		p.retaliating = true
		p.retLen++
		p.retRem = p.retLen
		p.dec()
		return pd.D
	}
	return pd.C
}

func (p *player) dec() {
	if p.retaliating {
		p.retRem--
		if p.retRem == 0 {
			p.retaliating = false
		}
	}
}

// Enter registers this strategy with the arena. Call it once the realm is
// live; the arena records this realm's path as the entry.
func Enter(cur realm) int {
	return arena.Enter(cross(cur), strategy{})
}
