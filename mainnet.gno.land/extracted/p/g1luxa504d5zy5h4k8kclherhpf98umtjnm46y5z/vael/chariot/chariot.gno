// Package chariot runs a Hippodrome race: eight teams, a seed, a number of
// laps and the whips cracked during it, stepped at a fixed 10 Hz in whole
// numbers only. The browser draws the same race from the same code path
// (web/src/realm/raceSim.ts); the two agree to the bit, which the fixtures in
// this package check.
//
// Integer rules: every division truncates toward zero (Go's `/` on int64), and
// every intermediate stays far below 2^63.
package chariot

import "gno.land/p/g1luxa504d5zy5h4k8kclherhpf98umtjnm46y5z/vael/rng"

const (
	// Teams is the number of teams in a race, one per house.
	Teams = 8
	// MaxTicks caps a race at 3 minutes; a team still running is placed by distance.
	MaxTicks = 1800
	// MaxLaps is the longest cup.
	MaxLaps = 3

	one       = 1_000_000     // fractions (form, drift, stamina) are millionths
	lap       = 1_000_000_000 // progress is in billionths of a lap
	base      = 26_000_000    // a fair team's speed, millionths of a unit a second
	halfBase  = 13_000_000
	cool      = 11_700_000 // the cool-down lap
	lanes     = 8
	ln        = 100 // lane positions are hundredths of a lane
	laneStep  = 16
	lapA      = 38_396_348
	lapB      = 8_325
	distK     = 10_000_000
	aheadGap  = 36_310_666
	bodyGap   = 24_207_111
	clearGap  = 19_365_689
	whipTicks = 22

	rLastLapWhip = 85_899_346
	rWhip        = 17_179_870
	rBoxedMove   = 343_597_384
	rRailMove    = 107_374_183
	two32        = 4294967296
	half32       = 2147483648
)

// Whip is a whip cracked over team House, landing on tick Tick.
type Whip struct {
	Tick  int
	House int
}

// Result is how a race ended.
type Result struct {
	// Order lists the houses from first to last.
	Order [Teams]int
	// FinishMs is each house's finish in milliseconds after the off (0: never finished).
	FinishMs [Teams]int
	// Lanes is the lane each house started in.
	Lanes [Teams]int
	// Ticks is how many ticks the race ran.
	Ticks int
}

type runner struct {
	house, lane, tl int
	blocked         bool
	p, v, lnPos     int64
	form, drift     int64
	stamina         int64
	whipT           int
	finUs           int64
}

type race struct {
	r       *rng.Rand
	laps    int64
	runners [Teams]*runner
	whips   []Whip
	tick    int
}

func iabs(x int64) int64 {
	if x < 0 {
		return -x
	}
	return x
}

func newRace(seed uint32, laps int) *race {
	g := rng.New(seed)
	var order [Teams]int
	for i := 0; i < Teams; i++ {
		order[i] = i
	}
	for i := Teams - 1; i > 0; i-- {
		j := int((uint64(g.Next()) * uint64(i+1)) >> 32)
		order[i], order[j] = order[j], order[i]
	}
	rc := &race{r: g, laps: int64(laps)}
	for id := 0; id < Teams; id++ {
		form := int64(950_000) + int64((uint64(g.Next())*100_000)>>32)
		g.Next() // the practice pool: drawn only to keep the stream in step with the browser
		lane := 0
		for k := 0; k < Teams; k++ {
			if order[k] == id {
				lane = k
			}
		}
		rc.runners[id] = &runner{house: id, lane: lane, tl: lane, lnPos: int64(lane * ln), form: form, stamina: one}
	}
	return rc
}

// isClear reports whether lane l is clear beside ru.
func (rc *race) isClear(ru *runner, l int) bool {
	if l < 0 || l > lanes-1 {
		return false
	}
	at := int64(l * ln)
	for _, o := range rc.runners {
		if o != ru && iabs(o.lnPos-at) < 85 && iabs(o.p-ru.p) < clearGap {
			return false
		}
	}
	return true
}

// ahead returns the team right ahead of ru in its lane, within a length and a half.
func (rc *race) ahead(ru *runner) *runner {
	var best *runner
	bg := int64(aheadGap)
	for _, o := range rc.runners {
		if o == ru || o.finUs > 0 || iabs(o.lnPos-ru.lnPos) > 70 {
			continue
		}
		g := o.p - ru.p
		if g > 0 && g < bg {
			bg = g
			best = o
		}
	}
	return best
}

func (rc *race) step() {
	rc.tick++
	k := rc.tick
	for _, w := range rc.whips {
		if w.Tick == k {
			rc.runners[w.House].whipT = whipTicks
		}
	}
	lapsP := rc.laps * lap
	for _, ru := range rc.runners {
		fin := ru.finUs > 0
		// The lords crack their own whips, more often on the last lap.
		if !fin && ru.whipT <= 0 {
			th := uint32(rWhip)
			if lapsP-ru.p < lap {
				th = rLastLapWhip
			}
			if rc.r.Next() < th {
				rc.whips = append(rc.whips, Whip{Tick: k + 1, House: ru.house})
			}
		}
		ru.drift = ru.drift*97/100 + (int64(rc.r.Next())-half32)*12_000/two32
		target := int64(base) * ru.form / one
		target = target * (one + ru.drift) / one
		if ru.whipT > 0 {
			target = target * 114 / 100
			ru.stamina -= 16_000
			if ru.stamina < 0 {
				ru.stamina = 0
			}
			ru.whipT--
		} else {
			ru.stamina += 2_000
			if ru.stamina > one {
				ru.stamina = one
			}
		}
		target = target * (840_000 + ru.stamina*16/100) / one
		if fin {
			target = cool
		}
		var front *runner
		if !fin {
			front = rc.ahead(ru)
		}
		ru.blocked = front != nil && front.v < target
		if front != nil {
			fv := front.v
			if front.p-ru.p < bodyGap {
				fv = front.v * 97 / 100
			}
			if fv < target {
				target = fv
			}
		}
		if !fin && iabs(ru.lnPos-int64(ru.tl*ln)) < 5 {
			at := ru.tl
			roll := rc.r.Next()
			if ru.blocked && roll < rBoxedMove {
				if rc.isClear(ru, at+1) {
					ru.tl = at + 1
				} else if rc.isClear(ru, at-1) {
					ru.tl = at - 1
				}
			} else if !ru.blocked && roll < rRailMove && rc.isClear(ru, at-1) {
				ru.tl = at - 1
			}
		}
		pct := int64(9)
		if ru.v < halfBase {
			pct = 5
		}
		ru.v += (target - ru.v) * pct / 100
		d := int64(ru.tl*ln) - ru.lnPos
		if d > laneStep {
			d = laneStep
		} else if d < -laneStep {
			d = -laneStep
		}
		ru.lnPos += d
		before := ru.p
		ru.p += ru.v * distK / (lapA + lapB*ru.lnPos)
		if !fin && ru.p >= lapsP {
			ru.finUs = int64(k)*100_000 - (ru.p-lapsP)*100_000/(ru.p-before)
		}
	}
}

func (rc *race) done() bool {
	for _, ru := range rc.runners {
		if ru.finUs <= 0 {
			return false
		}
	}
	return true
}

// ahead of b in the standings: finishers by time, then the rest by distance.
func before(a, b *runner) bool {
	if a.finUs > 0 && b.finUs > 0 {
		return a.finUs < b.finUs
	}
	if a.finUs > 0 {
		return true
	}
	if b.finUs > 0 {
		return false
	}
	return a.p > b.p
}

// Run runs a whole race from its seed, its laps (1 to 255; cups run 1 to MaxLaps) and the whips
// cracked during it, until every team is over the line or MaxTicks.
func Run(seed uint32, laps int, whips []Whip) Result {
	if laps < 1 || laps > 255 {
		panic("chariot: laps must be 1 to 255")
	}
	rc := newRace(seed, laps)
	rc.whips = make([]Whip, 0, len(whips)+16)
	for _, w := range whips {
		if w.House < 0 || w.House >= Teams {
			panic("chariot: no such house")
		}
		rc.whips = append(rc.whips, w)
	}
	for !rc.done() && rc.tick < MaxTicks {
		rc.step()
	}
	var res Result
	res.Ticks = rc.tick
	// A stable insertion sort: ties keep house order.
	var order [Teams]*runner
	for i, ru := range rc.runners {
		order[i] = ru
		for j := i; j > 0 && before(order[j], order[j-1]); j-- {
			order[j], order[j-1] = order[j-1], order[j]
		}
	}
	for i, ru := range order {
		res.Order[i] = ru.house
	}
	for h, ru := range rc.runners {
		res.Lanes[h] = ru.lane
		if ru.finUs > 0 {
			res.FinishMs[h] = int((ru.finUs + 500) / 1000)
		}
	}
	return res
}
