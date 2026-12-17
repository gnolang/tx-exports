package hearthstead

import "time"

const (
	Woodcutting = iota
	Quarrying
	Farming
	Fishing
	Trading
	numJobs
)

type Job struct {
	ID    int
	Name  string
	Verb  string
	Gives int
	Time  time.Duration
	Base  int64
	Emoji string
	Where string
}

var jobs = [numJobs]Job{
	{ID: Woodcutting, Name: "woodcutting", Verb: "cutting wood", Gives: Wood, Time: 4 * time.Hour, Base: 24, Emoji: "🪓", Where: "within 1 tile of a forest"},
	{ID: Quarrying, Name: "quarrying", Verb: "quarrying stone", Gives: Stone, Time: 4 * time.Hour, Base: 16, Emoji: "⛏️", Where: "within 1 tile of a mountain"},
	{ID: Farming, Name: "farming", Verb: "farming", Gives: Food, Time: 4 * time.Hour, Base: 30, Emoji: "🌾", Where: "on grass or a meadow"},
	{ID: Fishing, Name: "fishing", Verb: "fishing", Gives: Food, Time: 3 * time.Hour, Base: 20, Emoji: "🎣", Where: "within 1 tile of water"},
	{ID: Trading, Name: "trading", Verb: "trading", Gives: Gold, Time: 8 * time.Hour, Base: 6, Emoji: "🪙", Where: "anywhere"},
}

func jobByName(s string) (Job, bool) {
	for _, j := range jobs {
		if equalFold(j.Name, s) {
			return j, true
		}
	}
	return Job{}, false
}

// cannotWorkHere explains why a job is impossible at (x, y), or returns "".
func cannotWorkHere(j Job, x, y int) string {
	ok := true
	switch j.ID {
	case Woodcutting:
		ok = nearTerrain(x, y, 1, TForest)
	case Quarrying:
		ok = nearTerrain(x, y, 1, TMountain)
	case Farming:
		t := terrainAt(x, y)
		ok = t == TGrass || t == TFlowers
	case Fishing:
		ok = nearTerrain(x, y, 1, TWater)
	}
	if ok {
		return ""
	}
	return j.Name + " needs you to stand " + j.Where + "; you are on " + terrainNames[terrainAt(x, y)] + " at " + coordName(x, y)
}

// boostPctWithLM computes boost percent using a pre-scanned landmark bitmask.
func boostPctWithLM(job, x, y int, lmMask uint32) int64 {
	var p int64
	switch job {
	case Woodcutting:
		p = 25 * int64(minInt(countNear(Sawmill, x, y, BoostRadius), 2))
		if lmMask&(1<<uint(LAncientOak)) != 0 {
			p += 30
		}
	case Quarrying:
		p = 25 * int64(minInt(countNear(Quarry, x, y, BoostRadius), 2))
		if lmMask&(1<<uint(LGoldVein)) != 0 {
			p += 30
		}
	case Farming:
		p = 10 * int64(minInt(countNear(Field, x, y, BoostRadius), 4))
		if countNear(Windmill, x, y, BoostRadius) > 0 {
			p += 25
		}
		if lmMask&(1<<uint(LFertileGlade)) != 0 {
			p += 30
		}
	case Fishing:
		if b := buildingAt(x, y); b != nil && b.Kind == Bridge {
			p += 25
		}
		if lmMask&(1<<uint(LRichShoal)) != 0 {
			p += 30
		}
	case Trading:
		if countNear(Market, x, y, BoostRadius) > 0 {
			p = 50
		}
	}
	return p
}

// boostPct is the bonus from buildings within BoostRadius of (x, y) and rare
// landmarks within 1 tile, in percent.
func boostPct(job, x, y int) int64 {
	var lm uint32
	switch job {
	case Woodcutting:
		if nearLandmark(x, y, 1, LAncientOak) {
			lm = 1 << uint(LAncientOak)
		}
	case Quarrying:
		if nearLandmark(x, y, 1, LGoldVein) {
			lm = 1 << uint(LGoldVein)
		}
	case Farming:
		if nearLandmark(x, y, 1, LFertileGlade) {
			lm = 1 << uint(LFertileGlade)
		}
	case Fishing:
		if nearLandmark(x, y, 1, LRichShoal) {
			lm = 1 << uint(LRichShoal)
		}
	}
	return boostPctWithLM(job, x, y, lm)
}

// seasonPct is the season multiplier for a job, in percent.
func seasonPct(job int, t time.Time) int64 {
	s := seasonAt(t)
	switch {
	case job == Farming && s == Winter:
		return 50
	case job == Farming && s == Summer:
		return 125
	case job == Fishing && s == Winter:
		return 75
	case job == Woodcutting && s == Autumn:
		return 125
	case job == Quarrying && s == Spring:
		return 125
	}
	return 100
}

// jobYield is what a job pays: the season, festival and hunger of the day it
// started count, and building/landmark boosts around (x, y) at collection.
func jobYield(j Job, start time.Time, hungry bool, x, y int) int64 {
	n := j.Base * (100 + boostPct(j.ID, x, y)) / 100
	n = n * seasonPct(j.ID, start) / 100
	if festivalActive(start) {
		n = n * 125 / 100
	}
	if hungry {
		n = n * 80 / 100
	}
	if n < 1 {
		n = 1
	}
	return n
}

// forageInfo evaluates the 3x3 neighbourhood ONCE and returns jobID, resource,
// base amount, landmark bitmask, and final yield for (x, y).
func forageInfo(x, y int, now time.Time, hungry bool) (jid int, res int, amount int64, lmMask uint32) {
	center, tMask, lm := scan3x3(x, y)
	var base int64
	switch {
	case lm&(1<<uint(LGoldVein)) != 0:
		jid, res, base = Quarrying, Stone, 6
	case lm&(1<<uint(LAncientOak)) != 0:
		jid, res, base = Woodcutting, Wood, 8
	case lm&(1<<uint(LRichShoal)) != 0:
		jid, res, base = Fishing, Food, 8
	case lm&(1<<uint(LFertileGlade)) != 0:
		jid, res, base = Farming, Food, 8
	case tMask&(1<<uint(TForest)) != 0:
		jid, res, base = Woodcutting, Wood, 8
	case tMask&(1<<uint(TMountain)) != 0:
		jid, res, base = Quarrying, Stone, 6
	case tMask&(1<<uint(TWater)) != 0:
		jid, res, base = Fishing, Food, 8
	case center == TGrass || center == TFlowers:
		jid, res, base = Farming, Food, 8
	default:
		jid, res, base = Woodcutting, Wood, 5
	}
	n := base * (100 + boostPctWithLM(jid, x, y, lm)) / 100
	n = n * seasonPct(jid, now) / 100
	if festivalActive(now) {
		n = n * 125 / 100
	}
	if hungry {
		n = n * 80 / 100
	}
	if n < 1 {
		n = 1
	}
	return jid, res, n, lm
}

func minInt(a, b int) int {
	if a < b {
		return a
	}
	return b
}
