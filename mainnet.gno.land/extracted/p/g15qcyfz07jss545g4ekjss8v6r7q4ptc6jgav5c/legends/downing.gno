// The Downing strategy from Axelrod's first tournament (1980),
// ported from Axelrod-Python (axelrod_first.py, MIT); the code of the realm
// gno.land/r/g1t9su0ksjsgctq5jl07wswcp6433hf9uwnl0tk6/downing, with its types renamed.
package legends

import "gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/pd"

type downingStrategy struct{}

func (downingStrategy) Name() string { return "Downing" }

func (downingStrategy) NewPlayer(turns int, seed uint64) pd.Player {
	_, _ = turns, seed
	return &downingPlayer{}
}

type downingPlayer struct {
	afterC, afterD int
	coops, defs    int
}

func (p *downingPlayer) Move(mine, theirs []pd.Move) pd.Move {
	n := len(mine)
	m := p.move(mine, theirs)
	if m == pd.C {
		p.coops++
	} else {
		p.defs++
	}
	_ = n
	return m
}

func (p *downingPlayer) move(mine, theirs []pd.Move) pd.Move {
	n := len(mine)
	if n == 0 {
		return pd.D
	}
	if n == 1 {
		if theirs[0] == pd.C {
			p.afterC++
		}
		return pd.D
	}
	if mine[n-2] == pd.C && theirs[n-1] == pd.C {
		p.afterC++
	}
	if mine[n-2] == pd.D && theirs[n-1] == pd.C {
		p.afterD++
	}
	alpha := float64(p.afterC) / float64(p.coops+1)
	d := p.defs
	if d < 2 {
		d = 2
	}
	beta := float64(p.afterD) / float64(d)
	ec := alpha*pd.R + (1-alpha)*pd.S
	ed := beta*pd.T + (1-beta)*pd.P
	if ec > ed {
		return pd.C
	}
	if ec < ed {
		return pd.D
	}
	return mine[n-1].Flip()
}
