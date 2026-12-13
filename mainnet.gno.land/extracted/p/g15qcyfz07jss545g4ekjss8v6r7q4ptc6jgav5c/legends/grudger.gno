// The Grudger (Friedman) strategy from Axelrod's first tournament (1980),
// ported from Axelrod-Python (axelrod_first.py, MIT); the code of the realm
// gno.land/r/g1gutkcfmjefcffg3affjacjledfjs9zsy5j90d0/grudger, with its types renamed.
package legends

import "gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/pd"

type grudgerStrategy struct{}

func (grudgerStrategy) Name() string { return "Grudger (Friedman)" }

func (grudgerStrategy) NewPlayer(turns int, seed uint64) pd.Player {
	_, _ = turns, seed
	return &grudgerPlayer{}
}

type grudgerPlayer struct {
	grudge bool
}

func (p *grudgerPlayer) Move(mine, theirs []pd.Move) pd.Move {
	n := len(theirs)
	if n > 0 && theirs[n-1] == pd.D {
		p.grudge = true
	}
	if p.grudge {
		return pd.D
	}
	return pd.C
}
