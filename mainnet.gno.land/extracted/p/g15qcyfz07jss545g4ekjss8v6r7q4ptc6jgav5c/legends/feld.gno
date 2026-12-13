// The Feld strategy from Axelrod's first tournament (1980),
// ported from Axelrod-Python (axelrod_first.py, MIT); the code of the realm
// gno.land/r/g10vhfeyp4a9sntnd8lt4jjk02j2pztw0x09zvy2/feld, with its types renamed.
package legends

import "gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/pd"

type feldStrategy struct{}

func (feldStrategy) Name() string { return "Feld" }

func (feldStrategy) NewPlayer(turns int, seed uint64) pd.Player {
	_ = turns
	return &feldPlayer{r: pd.NewRand(seed)}
}

type feldPlayer struct {
	r *pd.Rand
}

func (p *feldPlayer) Move(mine, theirs []pd.Move) pd.Move {
	n := len(theirs)
	if n == 0 {
		return pd.C
	}
	if theirs[n-1] == pd.D {
		return pd.D
	}
	prob := 1.0 + (-0.5/200.0)*float64(n)
	if prob < 0.5 {
		prob = 0.5
	}
	return pd.Choose(p.r, prob)
}
