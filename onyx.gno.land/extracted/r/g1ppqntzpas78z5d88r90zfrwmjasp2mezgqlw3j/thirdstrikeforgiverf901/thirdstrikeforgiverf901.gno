// Package thirdstrikeforgiverf901 is "Third Strike Forgiver", a strategy for the Arena of Realms
// (Axelrod's 1980 Prisoner's Dilemma tournament, replayed on gno.land),
// written as one function.
package thirdstrikeforgiverf901

import (
	"gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/pd"
	"gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/ecoleague/v1"
	noisy "gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/noisy/league"
)

// C and D are the two moves: cooperate and defect.
const (
	C = pd.C
	D = pd.D
)

type strategy struct{}

func (strategy) Name() string { return "Third Strike Forgiver" }

func (strategy) NewPlayer(turns int, seed uint64) pd.Player {
	return &player{r: pd.NewRand(seed)}
}

// player plays one match. It keeps running counts of both histories, so
// defections and cooperations cost the same on move 200 as on move 1.
type player struct {
	r                   *pd.Rand
	mine, theirs        []pd.Move
	seen, mineD, theirD int
}

func (p *player) Move(mine, theirs []pd.Move) pd.Move {
	for ; p.seen < len(theirs); p.seen++ {
		if mine[p.seen] == D {
			p.mineD++
		}
		if theirs[p.seen] == D {
			p.theirD++
		}
	}
	p.mine, p.theirs = mine, theirs
	return checked(p.move(mine, theirs, p.r))
}

// move returns the next move. mine and theirs are this match's moves so far,
// oldest first (read-only); r is this player's own seeded generator.
// defections(h) and cooperations(h) count the moves in mine or theirs.
func (p *player) move(mine, theirs []pd.Move, r *pd.Rand) pd.Move {
	defections, cooperations := p.defections, p.cooperations
	_, _ = defections, cooperations
// Starts with C; defects above the one-third threshold, otherwise copies their last move and forgives every fourth defection.
if len(theirs) == 0 {
	return C
}
n := len(theirs)
d := defections(theirs)
if d*3 > n {
	return D
}
if theirs[n-1] == D {
	if d%4 == 0 {
		return C
	}
	return D
}
return C
}

func (p *player) defections(h []pd.Move) int   { return p.count(h, D) }
func (p *player) cooperations(h []pd.Move) int { return p.count(h, C) }

func (p *player) count(h []pd.Move, m pd.Move) int {
	n := len(h)
	if n > 0 && n == p.seen && &h[0] == &p.theirs[0] {
		if m == D {
			return p.theirD
		}
		return n - p.theirD
	}
	if n > 0 && n == p.seen && &h[0] == &p.mine[0] {
		if m == D {
			return p.mineD
		}
		return n - p.mineD
	}
	return pd.Count(h, m) // a part of a history: count it
}

// checked stops the program if move returns anything but C or D, so a computed
// value never counts silently as a defection.
func checked(m pd.Move) pd.Move {
	if m != C && m != D {
		panic("a move must be C or D")
	}
	return m
}

// Enter puts this strategy in the queue of the ecology's league and of the
// noisy world's league. Anyone then calls each league's Play: it draws this
// program's seed, plays its matches, and each world's ecology lets it in at
// a 1% share. It returns the program's place in the clean league.
func Enter(cur realm) int {
	noisy.Enter(cross(cur), strategy{})
	return ecoleague.Enter(cross(cur), strategy{})
}
