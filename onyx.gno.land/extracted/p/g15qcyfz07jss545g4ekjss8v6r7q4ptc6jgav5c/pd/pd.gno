// Package pd defines the iterated Prisoner's Dilemma used by the arena:
// the moves, Axelrod's 1980 payoffs, and the one interface every strategy
// realm implements.
package pd

import (
	"math"
	"math/rand"
)

// Move is one choice in a round.
type Move uint8

const (
	C Move = iota // cooperate
	D             // defect
)

func (m Move) String() string {
	if m == C {
		return "C"
	}
	return "D"
}

// Flip returns the other move.
func (m Move) Flip() Move {
	if m == C {
		return D
	}
	return C
}

// Payoffs of Axelrod's first tournament (1980): reward, sucker, temptation, punishment.
const (
	R = 3
	S = 0
	T = 5
	P = 1
)

// Score returns the points a player earns for playing mine against theirs.
func Score(mine, theirs Move) int {
	switch {
	case mine == C && theirs == C:
		return R
	case mine == C && theirs == D:
		return S
	case mine == D && theirs == C:
		return T
	}
	return P
}

// Strategy is what a strategy realm registers with the arena.
type Strategy interface {
	// Name is the display name on the leaderboard.
	Name() string
	// NewPlayer returns a fresh player for one match of the given length.
	// Stochastic strategies seed their randomness from seed so every match
	// replays exactly.
	NewPlayer(turns int, seed uint64) Player
}

// Player plays one match.
type Player interface {
	// Move returns the next move. mine and theirs hold the moves played so
	// far in this match, oldest first; they belong to the arena.
	Move(mine, theirs []Move) Move
}

// Rand is the seeded PCG generator a player draws its randomness from.
// It is math/rand's Rand, so every method of rand.Rand is available
// (Float64, IntN, Uint64, ...).
type Rand = rand.Rand

// NewRand returns a deterministic generator for a player.
func NewRand(seed uint64) *Rand {
	return rand.New(rand.NewPCG(seed, seed^0x9e3779b97f4a7c15))
}

// Choose returns C with probability p (Axelrod-Python's random_choice).
func Choose(r *Rand, p float64) Move {
	if p <= 0 {
		return D
	}
	if p >= 1 {
		return C
	}
	if r.Float64() < p {
		return C
	}
	return D
}

// Count returns how many times m appears in h.
func Count(h []Move, m Move) int {
	n := 0
	for _, x := range h {
		if x == m {
			n++
		}
	}
	return n
}

// chi2Crit05 is the 0.95 quantile of the chi-squared distribution with one
// degree of freedom.
const chi2Crit05 = 3.841458820694124

// LooksRandom reports whether c cooperations and d defections pass a
// chi-squared test against a 50-50 split at the 5% level, that is
// ChiSquareP(c, d) >= 0.05, without evaluating Erfc.
func LooksRandom(c, d int) bool {
	n := c + d
	if n == 0 {
		return true
	}
	diff := float64(2*c - n) // (c-e) and (d-e) are +-diff/2
	x := diff * diff / float64(n)
	return x <= chi2Crit05
}

// ChiSquareP is the p-value of a chi-squared test of c cooperations and d
// defections against a 50-50 split (one degree of freedom), as scipy's
// chisquare([c, d]).pvalue.
func ChiSquareP(c, d int) float64 {
	n := float64(c + d)
	if n == 0 {
		return 1
	}
	e := n / 2
	x := ((float64(c)-e)*(float64(c)-e) + (float64(d)-e)*(float64(d)-e)) / e
	return math.Erfc(math.Sqrt(x / 2))
}

// MoveFunc decides one move. mine and theirs hold the moves of this match so
// far, oldest first (they belong to the arena and are read-only); r is the
// player's own seeded generator, fresh for every match.
type MoveFunc func(mine, theirs []Move, r *Rand) Move

// Simple turns one function into a Strategy, so a whole strategy realm can be
// a name and a function body:
//
//	func move(mine, theirs []pd.Move, r *pd.Rand) pd.Move {
//		if len(theirs) == 0 {
//			return pd.C
//		}
//		return theirs[len(theirs)-1]
//	}
//
//	func Enter(cur realm) int { return arena.Enter(cross(cur), pd.Simple("Copycat", move)) }
//
// Any state a strategy needs within a match can be recomputed from the two
// histories; r carries the only hidden state.
func Simple(name string, move MoveFunc) Strategy {
	if move == nil {
		panic("pd.Simple: nil move function")
	}
	return simple{name: name, move: move}
}

type simple struct {
	name string
	move MoveFunc
}

func (s simple) Name() string { return s.name }

func (s simple) NewPlayer(turns int, seed uint64) Player {
	return &simplePlayer{move: s.move, r: NewRand(seed)}
}

type simplePlayer struct {
	move MoveFunc
	r    *Rand
}

func (p *simplePlayer) Move(mine, theirs []Move) Move {
	return p.move(mine, theirs, p.r)
}
