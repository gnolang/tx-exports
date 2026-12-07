// Package anonymous is the Anonymous strategy from Axelrod's first tournament (1980),
// ported from Axelrod-Python (axelrod_first.py, MIT) as its own realm.
package anonymous

import (
	"gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/pd"
	"gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/arena"
)

type strategy struct{}

func (strategy) Name() string { return "Anonymous" }

func (strategy) NewPlayer(turns int, seed uint64) pd.Player {
	_ = turns
	return &player{r: pd.NewRand(seed)}
}

type player struct {
	r *pd.Rand
}

func (p *player) Move(mine, theirs []pd.Move) pd.Move {
	prob := (3 + 4*p.r.Float64()) / 10
	return pd.Choose(p.r, prob)
}

// Enter registers this strategy with the arena. Call it once the realm is
// live; the arena records this realm's path as the entry.
func Enter(cur realm) int {
	return arena.Enter(cross(cur), strategy{})
}
