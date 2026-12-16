// Package halls judges the games played in the houses' halls. A round is
// played in the browser from a seed the kingdom rolled when the player
// entered; the browser records the player's moves, and the kingdom replays
// them here to decide the win instead of taking the player's word.
//
// The browser draws each game from the same generator (gno.land/p/g1luxa504d5zy5h4k8kclherhpf98umtjnm46y5z/vael/rng
// and web/src/games/seeded.ts), so both sides see the same shuffles,
// sequences and schedules.
package halls

import "gno.land/p/g1luxa504d5zy5h4k8kclherhpf98umtjnm46y5z/vael/rng"

// The halls, one per house, and the Library.
const (
	Signals = 0 // House Ashveil: Lantern Signals
	Axes    = 1 // House Corrin: Axes at the boar
	Cups    = 2 // House Velmont: the Vintner's Cups
	Asp     = 3 // House Thorne: the asp's basket
	Archery = 4 // House Halloway: the long range
	Forge   = 5 // House Draven: the forge
	Stones  = 6 // House Marrow: stones on the ice
	Falcon  = 7 // House Sorrel: the falcon hunt
	Library = 8 // Hobb's dice table (Liar's Dice), judged by the kingdom itself

	// MaxMoves bounds a round's recorded moves, so judging has a bounded cost.
	MaxMoves = 256
)

// Verdict is the kingdom's ruling on a round.
type Verdict struct {
	Won   bool
	Grade int // how well it was won, 0 to 100
	Score int // the game's own count: rounds cleared, ships brought in...
}

// Judged reports whether the kingdom can judge hall h yet. A hall that isn't
// judged can be played, but a win there earns no favour.
func Judged(h int) bool {
	return h == Cups || h == Signals || h == Asp || h == Forge
}

// Judge replays a round of hall h from its seed and the player's moves.
// moves holds one base-36 digit per byte (0 to 35: the slot lifted, the lamp
// answered, or part of a tick count); see each game's judge for its meaning.
func Judge(h int, seed uint32, moves []byte) Verdict {
	if len(moves) > MaxMoves {
		panic("halls: too many moves")
	}
	switch h {
	case Cups:
		return grade(judgeCups(seed, moves), CupsToWin, CupsRounds)
	case Signals:
		saved, _ := judgeSignals(seed, moves)
		return grade(saved, SignalsToWin, SignalsMaxShips)
	case Asp:
		return aspVerdict(judgeAsp(seed, moves))
	case Forge:
		q := judgeForge(seed, moves)
		v := Verdict{Score: q}
		if q >= ForgeToWin {
			v.Won, v.Grade = true, (q-ForgeToWin)*5/2
		}
		return v
	}
	panic("halls: this hall isn't judged yet")
}

// grade turns a score into a verdict: a win from `win` up, graded by how far
// past it the score got, out of `top`.
func grade(score, win, top int) Verdict {
	v := Verdict{Score: score}
	if score >= win {
		v.Won = true
		v.Grade = (score - win + 1) * 100 / (top - win + 1)
	}
	return v
}

// ---------- The Vintner's Cups ----------

const (
	CupsRounds = 5
	CupsToWin  = 3
)

// judgeCups returns the rounds cleared. A gold ram goes under cup 1, which
// starts in slot 1; moves[i] is the slot (0-2) lifted in round i+1. Rounds
// count up to the first miss.
func judgeCups(seed uint32, moves []byte) int {
	r := rng.New(seed)
	slot := [3]int{0, 1, 2} // slot[cup] is the table position that cup is in
	cleared := 0
	for round := 1; round <= CupsRounds; round++ {
		swaps := 3 + round*2
		for i := 0; i < swaps; i++ {
			a := int(r.Int(3))
			b := int(r.Int(2))
			if b >= a {
				b++
			}
			// From the fourth round the vintner feints: it only looks like a swap.
			feint := round >= 4 && r.Chance(28)
			if !feint {
				ca, cb := cupAt(slot, a), cupAt(slot, b)
				slot[ca], slot[cb] = b, a
			}
		}
		if len(moves) >= round && int(moves[round-1]) == slot[1] {
			cleared++
		} else {
			break
		}
	}
	return cleared
}

func cupAt(slot [3]int, pos int) int {
	if slot[0] == pos {
		return 0
	}
	if slot[1] == pos {
		return 1
	}
	return 2
}

// ---------- Lantern Signals ----------

const (
	SignalsToWin     = 6
	SignalsMaxShips  = 8
	SignalsMaxWrecks = 3
	// TooSlow is recorded in place of a lamp when the answer ran out of time.
	TooSlow = 9
)

// judgeSignals returns (ships brought in, wrecks). Ships flash a sequence of
// lamps (0-3), one longer every few ships; moves are every lamp answered, in
// order. A wrong lamp (or TooSlow) wrecks that ship and the next lamp answers
// the next ship.
func judgeSignals(seed uint32, moves []byte) (saved, wrecks int) {
	r := rng.New(seed)
	it := 0
	for saved < SignalsMaxShips && wrecks < SignalsMaxWrecks {
		n := 3 + saved*3/4
		// The whole sequence is drawn first, so the generator stays in step with the browser.
		seq := make([]byte, n)
		for i := 0; i < n; i++ {
			seq[i] = byte(r.Int(4))
		}
		wrecked := false
		for i := 0; i < n; i++ {
			if it >= len(moves) {
				return saved, wrecks // walked out: this ship never came in
			}
			got := moves[it]
			it++
			if got != seq[i] {
				wrecks++
				wrecked = true
				break
			}
		}
		if !wrecked {
			saved++
		}
	}
	return saved, wrecks
}
