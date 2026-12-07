// The Grofman strategy from Axelrod's first tournament (1980),
// ported from Axelrod-Python (axelrod_first.py, MIT); the code of the realm
// gno.land/r/g1g26utxtp49k7ykrk6xy0md99ajgwh6n9yltw54/grofman, with its types renamed.
package legends

import "gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/pd"

type grofmanStrategy struct{}

func (grofmanStrategy) Name() string { return "Grofman" }

func (grofmanStrategy) NewPlayer(turns int, seed uint64) pd.Player {
	_ = turns
	return &grofmanPlayer{r: pd.NewRand(seed)}
}

type grofmanPlayer struct {
	r *pd.Rand
}

func (p *grofmanPlayer) Move(mine, theirs []pd.Move) pd.Move {
	n := len(theirs)
	if n == 0 || mine[n-1] == theirs[n-1] {
		return pd.C
	}
	return pd.Choose(p.r, 2.0/7.0)
}
