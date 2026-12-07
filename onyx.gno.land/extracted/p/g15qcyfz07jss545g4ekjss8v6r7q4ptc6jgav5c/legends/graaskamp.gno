// The Graaskamp strategy from Axelrod's first tournament (1980),
// ported from Axelrod-Python (axelrod_first.py, MIT); the code of the realm
// gno.land/r/g1hrz9mzw38vf5ueathtmn3h5rsum4v0ty9kwf9h/graaskamp, with its types renamed.
package legends

import "gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/pd"

type graaskampStrategy struct{}

func (graaskampStrategy) Name() string { return "Graaskamp" }

func (graaskampStrategy) NewPlayer(turns int, seed uint64) pd.Player {
	_ = turns
	return &graaskampPlayer{r: pd.NewRand(seed)}
}

type graaskampPlayer struct {
	r       *pd.Rand
	random  bool
	next    int
	coops   int  // opponent cooperations so far
	notTFT  bool // opponent once failed to copy our previous move
	notTwin bool // opponent once played differently from us
}

func (p *graaskampPlayer) Move(mine, theirs []pd.Move) pd.Move {
	n := len(mine)
	if n == 0 {
		p.next = -1
		return pd.C
	}
	// Update the running checks with the newest round only, so a move costs
	// O(1) instead of rescanning the whole history (same result as
	// Axelrod-Python's all(...) scans).
	if theirs[n-1] == pd.C {
		p.coops++
	}
	if n >= 2 && theirs[n-1] != mine[n-2] {
		p.notTFT = true
	}
	if theirs[n-1] != mine[n-1] {
		p.notTwin = true
	}
	if n < 56 {
		if theirs[n-1] == pd.D || n == 50 {
			return pd.D
		}
		return pd.C
	}
	if pd.LooksRandom(p.coops, n-p.coops) {
		p.random = true
	}
	if p.random {
		return pd.D
	}
	if !p.notTFT || !p.notTwin {
		return theirs[n-1]
	}
	if p.next < 0 {
		p.next = 5 + p.r.IntN(11) + n
	}
	if n == p.next {
		p.next = 5 + p.r.IntN(11) + n
		return pd.D
	}
	return pd.C
}
