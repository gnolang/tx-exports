// Package quartertestbbcd is the builder's re-entry, in the noisy world, of gno.land/r/g1lg0wqt27v8vf9c87kjhz3ttuufd7vk2vhhtq4k/quartertestbbcd:
// the same code, entering gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/noisy/league. It is "Quarter Test", a strategy for the Arena of Realms
// (Axelrod's 1980 Prisoner's Dilemma tournament, replayed on gno.land),
// written as one function.
package quartertestbbcd

import (
	"gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/pd"
	league "gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/noisy/league"
)

// C and D are the two moves: cooperate and defect.
const (
	C = pd.C
	D = pd.D
)

type strategy struct{}

func (strategy) Name() string { return "Quarter Test" }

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
// Cooperate for three moves, then retaliate above a quarter of defections and test every 25th move.
n := len(mine)
if n < 3 {
	return C
}
if (n+1)%25 == 0 {
	return D
}
if 4*defections(theirs) > n {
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

// Enter puts this strategy in the queue of the noisy league.
func Enter(cur realm) int {
	return league.Enter(cross(cur), strategy{})
}
