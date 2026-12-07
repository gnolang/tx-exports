// The Random strategy from Axelrod's first tournament (1980),
// ported from Axelrod-Python (axelrod_first.py, MIT); the code of the realm
// gno.land/r/g183wtj820uc649d7a4g45ec3xdc4vdr20ht6m82/random, with its types renamed.
package legends

import "gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/pd"

type randomStrategy struct{}

func (randomStrategy) Name() string { return "Random" }

func (randomStrategy) NewPlayer(turns int, seed uint64) pd.Player {
	_ = turns
	return &randomPlayer{r: pd.NewRand(seed)}
}

type randomPlayer struct {
	r *pd.Rand
}

func (p *randomPlayer) Move(mine, theirs []pd.Move) pd.Move {
	return pd.Choose(p.r, 0.5)
}
