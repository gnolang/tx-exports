// The Shubik strategy from Axelrod's first tournament (1980),
// ported from Axelrod-Python (axelrod_first.py, MIT); the code of the realm
// gno.land/r/g1nhpuhqvgs54dewz8a0hyemrt6n5vveey8pz2nh/shubik, with its types renamed.
package legends

import "gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/pd"

type shubikStrategy struct{}

func (shubikStrategy) Name() string { return "Shubik" }

func (shubikStrategy) NewPlayer(turns int, seed uint64) pd.Player {
	_, _ = turns, seed
	return &shubikPlayer{}
}

type shubikPlayer struct {
	retaliating    bool
	retLen, retRem int
}

func (p *shubikPlayer) Move(mine, theirs []pd.Move) pd.Move {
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

func (p *shubikPlayer) dec() {
	if p.retaliating {
		p.retRem--
		if p.retRem == 0 {
			p.retaliating = false
		}
	}
}
