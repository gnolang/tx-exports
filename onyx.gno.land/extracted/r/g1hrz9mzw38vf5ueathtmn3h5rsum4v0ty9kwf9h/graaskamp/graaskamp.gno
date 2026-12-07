// Package graaskamp is the Graaskamp strategy from Axelrod's first tournament (1980),
// ported from Axelrod-Python (axelrod_first.py, MIT) as its own realm.
package graaskamp

import (
	"gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/pd"
	"gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/arena"
)

type strategy struct{}

func (strategy) Name() string { return "Graaskamp" }

func (strategy) NewPlayer(turns int, seed uint64) pd.Player {
	_ = turns
	return &player{r: pd.NewRand(seed)}
}

type player struct {
	r       *pd.Rand
	random  bool
	next    int
	coops   int  // opponent cooperations so far
	notTFT  bool // opponent once failed to copy our previous move
	notTwin bool // opponent once played differently from us
}

func (p *player) Move(mine, theirs []pd.Move) pd.Move {
	n := len(mine)
	if n == 0 {
		p.next = -1
		return pd.C
	}
	// Update the running checks with the newest round only, so a move costs
	// O(1) instead of rescanning the whole history (same result as
	// Axelrod-Python's all(...) scans).
	if theirs[n-1] == pd.C {
		p.coops++
	}
	if n >= 2 && theirs[n-1] != mine[n-2] {
		p.notTFT = true
	}
	if theirs[n-1] != mine[n-1] {
		p.notTwin = true
	}
	if n < 56 {
		if theirs[n-1] == pd.D || n == 50 {
			return pd.D
		}
		return pd.C
	}
	if pd.LooksRandom(p.coops, n-p.coops) {
		p.random = true
	}
	if p.random {
		return pd.D
	}
	if !p.notTFT || !p.notTwin {
		return theirs[n-1]
	}
	if p.next < 0 {
		p.next = 5 + p.r.IntN(11) + n
	}
	if n == p.next {
		p.next = 5 + p.r.IntN(11) + n
		return pd.D
	}
	return pd.C
}

// Enter registers this strategy with the arena. Call it once the realm is
// live; the arena records this realm's path as the entry.
func Enter(cur realm) int {
	return arena.Enter(cross(cur), strategy{})
}
