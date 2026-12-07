// The Joss strategy from Axelrod's first tournament (1980),
// ported from Axelrod-Python (axelrod_first.py, MIT); the code of the realm
// gno.land/r/g1632896qktr029ltftxuge4wkj98fxy2xx2qngu/joss, with its types renamed.
package legends

import "gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/pd"

type jossStrategy struct{}

func (jossStrategy) Name() string { return "Joss" }

func (jossStrategy) NewPlayer(turns int, seed uint64) pd.Player {
	_ = turns
	return &jossPlayer{r: pd.NewRand(seed)}
}

type jossPlayer struct {
	r *pd.Rand
}

func (p *jossPlayer) Move(mine, theirs []pd.Move) pd.Move {
	n := len(theirs)
	if n == 0 {
		return pd.C
	}
	if theirs[n-1] == pd.D {
		return pd.D
	}
	return pd.Choose(p.r, 0.9)
}
