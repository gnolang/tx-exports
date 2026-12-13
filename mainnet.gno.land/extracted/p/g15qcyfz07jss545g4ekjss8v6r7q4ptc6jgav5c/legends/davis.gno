// The Davis strategy from Axelrod's first tournament (1980),
// ported from Axelrod-Python (axelrod_first.py, MIT); the code of the realm
// gno.land/r/g1my6ey2yrc0as6vkjkqnkaejxh5eg8pw9s44kf2/davis, with its types renamed.
package legends

import "gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/pd"

type davisStrategy struct{}

func (davisStrategy) Name() string { return "Davis" }

func (davisStrategy) NewPlayer(turns int, seed uint64) pd.Player {
	_, _ = turns, seed
	return &davisPlayer{}
}

type davisPlayer struct {
	grudge bool
}

func (p *davisPlayer) Move(mine, theirs []pd.Move) pd.Move {
	n := len(theirs)
	if n > 0 && theirs[n-1] == pd.D {
		p.grudge = true
	}
	if n < 10 || !p.grudge {
		return pd.C
	}
	return pd.D
}
