// Package nydegger is the Nydegger strategy from Axelrod's first tournament (1980),
// ported from Axelrod-Python (axelrod_first.py, MIT) as its own realm.
package nydegger

import (
	"gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/pd"
	"gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/arena"
)

type strategy struct{}

func (strategy) Name() string { return "Nydegger" }

func (strategy) NewPlayer(turns int, seed uint64) pd.Player {
	_, _ = turns, seed
	return &player{}
}

type player struct {
}

func (p *player) Move(mine, theirs []pd.Move) pd.Move {
	n := len(theirs)
	switch {
	case n == 0:
		return pd.C
	case n == 1:
		return theirs[0]
	case n == 2:
		if theirs[0] == pd.D && theirs[1] == pd.C {
			return pd.D
		}
		return theirs[1]
	}
	a := 16*outcome(mine[n-1], theirs[n-1]) + 4*outcome(mine[n-2], theirs[n-2]) + outcome(mine[n-3], theirs[n-3])
	switch a {
	case 1, 6, 7, 17, 22, 23, 26, 29, 30, 31, 33, 38, 39, 45, 49, 54, 55, 58, 61:
		return pd.D
	}
	return pd.C
}

// outcome counts the other's defection as 2 and one's own as 1.
func outcome(mine, theirs pd.Move) int {
	v := 0
	if theirs == pd.D {
		v += 2
	}
	if mine == pd.D {
		v++
	}
	return v
}

// Enter registers this strategy with the arena. Call it once the realm is
// live; the arena records this realm's path as the entry.
func Enter(cur realm) int {
	return arena.Enter(cross(cur), strategy{})
}
