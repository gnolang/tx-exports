// Package tidemanchieruzzi is the Tideman and Chieruzzi strategy from Axelrod's first tournament (1980),
// ported from Axelrod-Python (axelrod_first.py, MIT) as its own realm.
package tidemanchieruzzi

import (
	"math"

	"gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/pd"
	"gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/arena"
)

type strategy struct{}

func (strategy) Name() string { return "Tideman and Chieruzzi" }

func (strategy) NewPlayer(turns int, seed uint64) pd.Player {
	_ = seed
	return &player{turns: turns}
}

type player struct {
	turns             int
	retaliating       bool
	retLen, retRem    int
	myScore, oppScore int
	lastFresh         int
	fresh             bool
	oppDefs           int
}

func (p *player) Move(mine, theirs []pd.Move) pd.Move {
	m := p.move(mine, theirs)
	if len(mine) >= p.turns-2 {
		return pd.D // defects on the last two moves
	}
	return m
}

func (p *player) dec() {
	if p.retaliating {
		p.retRem--
		if p.retRem == 0 {
			p.retaliating = false
		}
	}
}

func (p *player) move(mine, theirs []pd.Move) pd.Move {
	n := len(theirs)
	if n == 0 {
		return pd.C
	}
	if theirs[n-1] == pd.D {
		p.oppDefs++
	}
	p.myScore += pd.Score(mine[n-1], theirs[n-1])
	p.oppScore += pd.Score(theirs[n-1], mine[n-1])
	if p.fresh {
		p.fresh = false
		return pd.C
	}
	round := n + 1
	if p.lastFresh == 0 || round-p.lastFresh >= 20 {
		if p.myScore-p.oppScore >= 10 && p.turns-round >= 10 && theirs[n-1] == pd.C {
			N := float64(n)
			sd := math.Sqrt(N) / 2
			lower, upper := N/2-3*sd, N/2+3*sd
			if float64(p.oppDefs) <= lower || float64(p.oppDefs) >= upper {
				p.lastFresh = round
				p.retaliating, p.retLen, p.retRem, p.oppDefs = false, 0, 0, 0
				p.fresh = true
				return pd.C
			}
		}
	}
	if p.retaliating {
		p.dec()
		return pd.D
	}
	if theirs[n-1] == pd.D {
		p.retaliating = true
		p.retLen++
		p.retRem = p.retLen
		p.dec()
		return pd.D
	}
	return pd.C
}

// Enter registers this strategy with the arena. Call it once the realm is
// live; the arena records this realm's path as the entry.
func Enter(cur realm) int {
	return arena.Enter(cross(cur), strategy{})
}
