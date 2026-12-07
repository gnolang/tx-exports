// The Anonymous strategy from Axelrod's first tournament (1980),
// ported from Axelrod-Python (axelrod_first.py, MIT); the code of the realm
// gno.land/r/g1wq8plucx04yzkgctjeegklxc0t2gk5rwx6u8c7/anonymous, with its types renamed.
package legends

import "gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/pd"

type anonymousStrategy struct{}

func (anonymousStrategy) Name() string { return "Anonymous" }

func (anonymousStrategy) NewPlayer(turns int, seed uint64) pd.Player {
	_ = turns
	return &anonymousPlayer{r: pd.NewRand(seed)}
}

type anonymousPlayer struct {
	r *pd.Rand
}

func (p *anonymousPlayer) Move(mine, theirs []pd.Move) pd.Move {
	prob := (3 + 4*p.r.Float64()) / 10
	return pd.Choose(p.r, prob)
}
