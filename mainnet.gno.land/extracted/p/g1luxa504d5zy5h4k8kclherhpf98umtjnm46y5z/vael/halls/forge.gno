package halls

import "gno.land/p/g1luxa504d5zy5h4k8kclherhpf98umtjnm46y5z/vael/rng"

// ---------- The Forge (House Draven) ----------
//
// Three heats, fourteen strikes each. A ring closes on every beat: strike as
// it closes. Within 70 ms is perfect (full credit), within 155 ms good (62%),
// within 300 ms a miss that cracks the steel; a beat let go 200 ms by is a miss
// too. The rhythm quickens heat by heat, and the third swings in one of four
// patterns, drawn from the round's seed. Quality 60% or better wins.
//
// moves are every strike, heat by heat: the time since the heat's first ring,
// in hundredths of a second, as three base-36 digits (000 to zzy), and zzz to
// end a heat. The browser judges its strikes by the same rule on the same
// whole hundredths (web/src/games/judges.ts), so both sides agree.

const (
	ForgeHeats = 3
	ForgePer   = 14
	ForgeTotal = ForgeHeats * ForgePer
	ForgeToWin = 60 // quality, percent

	forgeEndHeat = 36*36*36 - 1 // zzz
	forgeSwing   = 120          // ms: the hammer can't come down twice faster
)

var (
	forgeIV = [ForgeHeats]int{920, 760, 700} // ms a beat, heat by heat
	// The third heat's swings, in half beats.
	forgeSwings = [4][8]int{
		{2, 2, 1, 1, 2, 1, 1, 2},
		{2, 1, 1, 2, 2, 1, 1, 2},
		{1, 1, 2, 2, 2, 1, 1, 2},
		{2, 1, 1, 1, 1, 2, 2, 2},
	}
)

// ForgeBeats returns a heat's beats, in ms from its first ring. swing is the
// third heat's pattern (drawn once per round: rng.Int(4) on the seed).
func ForgeBeats(heat, swing int) [ForgePer]int {
	iv := forgeIV[heat]
	var out [ForgePer]int
	t := iv * 22 / 10 // a two-beat count-in
	for i := 0; i < ForgePer; i++ {
		out[i] = t
		half := 2
		if heat == ForgeHeats-1 {
			half = forgeSwings[swing][i%8]
		}
		t += iv * half / 2
	}
	return out
}

// ForgeSwing draws the third heat's pattern from the seed.
func ForgeSwing(seed uint32) int {
	return int(rng.New(seed).Int(4))
}

// ForgeStrike judges one strike at ms against a heat's beats: which beat it
// took (-1 for none) and its credit (100 perfect, 62 good, 0 miss).
func ForgeStrike(beats [ForgePer]int, done *[ForgePer]bool, ms int) (int, int) {
	best, err := -1, 1<<30
	for i, bt := range beats {
		if done[i] {
			continue
		}
		e := abs(ms - bt)
		if e < err {
			best, err = i, e
		}
	}
	if best < 0 || err >= 300 {
		return -1, 0
	}
	done[best] = true
	switch {
	case err < 70:
		return best, 100
	case err < 155:
		return best, 62
	}
	return best, 0
}

// ForgeLetGo marks the beats left 200 ms behind at ms as missed, and returns how many.
func ForgeLetGo(beats [ForgePer]int, done *[ForgePer]bool, ms int) int {
	n := 0
	for i, bt := range beats {
		if !done[i] && ms > bt+200 {
			done[i] = true
			n++
		}
	}
	return n
}

// judgeForge returns the blade's quality, in percent.
func judgeForge(seed uint32, moves []byte) int {
	if len(moves)%3 != 0 {
		panic("halls: forge moves come in threes")
	}
	swing := ForgeSwing(seed)
	credit, heat, last := 0, 0, -1<<30
	var done [ForgePer]bool
	beats := ForgeBeats(0, swing)
	for i := 0; i < len(moves) && heat < ForgeHeats; i += 3 {
		v := int(moves[i])*36*36 + int(moves[i+1])*36 + int(moves[i+2])
		if v == forgeEndHeat {
			heat++
			done = [ForgePer]bool{}
			last = -1 << 30
			if heat < ForgeHeats {
				beats = ForgeBeats(heat, swing)
			}
			continue
		}
		ms := v * 10
		if ms < last {
			panic("halls: strikes out of order")
		}
		if ms-last < forgeSwing {
			continue
		}
		last = ms
		ForgeLetGo(beats, &done, ms)
		_, c := ForgeStrike(beats, &done, ms)
		credit += c
	}
	return credit / ForgeTotal
}

func abs(x int) int {
	if x < 0 {
		return -x
	}
	return x
}
