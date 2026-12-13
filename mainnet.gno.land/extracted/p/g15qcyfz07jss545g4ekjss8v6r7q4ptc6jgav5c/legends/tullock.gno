// The Tullock strategy from Axelrod's first tournament (1980),
// ported from Axelrod-Python (axelrod_first.py, MIT); the code of the realm
// gno.land/r/g17wsqfxsk2mgxr9lcpms86wdtaa7s6svll4fv06/tullock, with its types renamed.
package legends

import "gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/pd"

type tullockStrategy struct{}

func (tullockStrategy) Name() string { return "Tullock" }

func (tullockStrategy) NewPlayer(turns int, seed uint64) pd.Player {
	_ = turns
	return &tullockPlayer{r: pd.NewRand(seed)}
}

type tullockPlayer struct {
	r *pd.Rand
}

func (p *tullockPlayer) Move(mine, theirs []pd.Move) pd.Move {
	n := len(theirs)
	if n < 11 {
		return pd.C
	}
	c := pd.Count(theirs[n-10:], pd.C)
	prob := float64(c)/10.0 - 0.10
	if prob < 0 {
		prob = 0
	}
	return pd.Choose(p.r, prob)
}
