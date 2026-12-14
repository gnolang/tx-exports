package halls

import "gno.land/p/g1luxa504d5zy5h4k8kclherhpf98umtjnm46y5z/vael/rng"

// Solve returns perfect play for a judged hall: the moves that clear every
// round of the seed. The seed is public once a round is entered, so this
// gives nothing away; it is here for tests and for anyone checking a
// verdict by hand.
func Solve(h int, seed uint32) []byte {
	switch h {
	case Cups:
		return solveCups(seed)
	case Signals:
		return solveSignals(seed)
	}
	panic("halls: this hall isn't judged yet")
}

func solveCups(seed uint32) []byte {
	r := rng.New(seed)
	slot := [3]int{0, 1, 2}
	out := make([]byte, 0, CupsRounds)
	for round := 1; round <= CupsRounds; round++ {
		for i := 0; i < 3+round*2; i++ {
			a := int(r.Int(3))
			b := int(r.Int(2))
			if b >= a {
				b++
			}
			if !(round >= 4 && r.Chance(28)) {
				ca, cb := cupAt(slot, a), cupAt(slot, b)
				slot[ca], slot[cb] = b, a
			}
		}
		out = append(out, byte(slot[1]))
	}
	return out
}

func solveSignals(seed uint32) []byte {
	r := rng.New(seed)
	var out []byte
	for saved := 0; saved < SignalsMaxShips; saved++ {
		n := 3 + saved*3/4
		for i := 0; i < n; i++ {
			out = append(out, byte(r.Int(4)))
		}
	}
	return out
}
