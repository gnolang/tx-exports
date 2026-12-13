// The Nydegger strategy from Axelrod's first tournament (1980),
// ported from Axelrod-Python (axelrod_first.py, MIT); the code of the realm
// gno.land/r/g1rkrd3c3jrvfzqf7ueepqdy46j28a5daz53ys0u/nydegger, with its types renamed.
package legends

import "gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/pd"

type nydeggerStrategy struct{}

func (nydeggerStrategy) Name() string { return "Nydegger" }

func (nydeggerStrategy) NewPlayer(turns int, seed uint64) pd.Player {
	_, _ = turns, seed
	return &nydeggerPlayer{}
}

type nydeggerPlayer struct {
}

func (p *nydeggerPlayer) Move(mine, theirs []pd.Move) pd.Move {
	n := len(theirs)
	switch {
	case n == 0:
		return pd.C
	case n == 1:
		return theirs[0]
	case n == 2:
		if theirs[0] == pd.D && theirs[1] == pd.C {
			return pd.D
		}
		return theirs[1]
	}
	a := 16*nydeggerOutcome(mine[n-1], theirs[n-1]) + 4*nydeggerOutcome(mine[n-2], theirs[n-2]) + nydeggerOutcome(mine[n-3], theirs[n-3])
	switch a {
	case 1, 6, 7, 17, 22, 23, 26, 29, 30, 31, 33, 38, 39, 45, 49, 54, 55, 58, 61:
		return pd.D
	}
	return pd.C
}

// nydeggerOutcome counts the other's defection as 2 and one's own as 1.
func nydeggerOutcome(mine, theirs pd.Move) int {
	v := 0
	if theirs == pd.D {
		v += 2
	}
	if mine == pd.D {
		v++
	}
	return v
}
