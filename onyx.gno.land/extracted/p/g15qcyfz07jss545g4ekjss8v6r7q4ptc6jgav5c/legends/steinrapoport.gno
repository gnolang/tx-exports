// The Stein and Rapoport strategy from Axelrod's first tournament (1980),
// ported from Axelrod-Python (axelrod_first.py, MIT); the code of the realm
// gno.land/r/g1veezsurahl9p54frzw6pj39f7ueapha8g9zqyx/steinrapoport, with its types renamed.
package legends

import "gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/pd"

type steinrapoportStrategy struct{}

func (steinrapoportStrategy) Name() string { return "Stein and Rapoport" }

func (steinrapoportStrategy) NewPlayer(turns int, seed uint64) pd.Player {
	_ = seed
	return &steinrapoportPlayer{turns: turns}
}

type steinrapoportPlayer struct {
	turns  int
	random bool
}

func (p *steinrapoportPlayer) Move(mine, theirs []pd.Move) pd.Move {
	n := len(theirs)
	round := n + 1
	var m pd.Move
	switch {
	case round < 5:
		m = pd.C
	case round < 15:
		m = theirs[n-1]
	default:
		if round%15 == 0 {
			c := pd.Count(theirs, pd.C)
			p.random = pd.LooksRandom(c, n-c)
		}
		if p.random {
			m = pd.D
		} else {
			m = theirs[n-1]
		}
	}
	if n >= p.turns-2 {
		return pd.D // defects on the last two moves
	}
	return m
}
