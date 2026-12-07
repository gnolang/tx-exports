// The Tit For Tat strategy from Axelrod's first tournament (1980),
// ported from Axelrod-Python (axelrod_first.py, MIT); the code of the realm
// gno.land/r/g1zn7u4eydgf9nmjknj7cc2um9ym5gekscxq8324/tft, with its types renamed.
package legends

import "gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/pd"

type tftStrategy struct{}

func (tftStrategy) Name() string { return "Tit For Tat" }

func (tftStrategy) NewPlayer(turns int, seed uint64) pd.Player {
	_, _ = turns, seed
	return &tftPlayer{}
}

type tftPlayer struct {
}

func (p *tftPlayer) Move(mine, theirs []pd.Move) pd.Move {
	n := len(theirs)
	if n == 0 {
		return pd.C
	}
	return theirs[n-1]
}
