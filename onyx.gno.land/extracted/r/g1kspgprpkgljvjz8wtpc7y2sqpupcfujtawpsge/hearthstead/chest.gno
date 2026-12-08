package hearthstead

import (
	"chain"
	"crypto/sha256"
	"strconv"
	"time"
)

// The daily chest stands by your house. Open it once per UTC day, at home,
// for a gift. Opening it on consecutive days builds a streak: each day of the
// streak gives more, and every 7th day is a big one. What is inside is fixed
// by your address and the day, so it cannot be rerolled.

const (
	ChestStreakCycle = 7
	isleChestX       = 4
	isleChestY       = 2
)

type ChestGift struct {
	Res     Bundle
	Crop    int // produce put in your depot, or -1
	Units   int64
	Lucky   bool // a rare extra handful of gold
	Streak  int
	Summary string
}

// chestRoll is the deterministic gift for a villager, day and streak day (1..7).
func chestRoll(a address, day int64, streak int) ChestGift {
	h := sha256.Sum256([]byte("hearthstead/chest/" + a.String() + "/" + strconv.FormatInt(day, 10)))
	d := int64(streak)
	g := ChestGift{Crop: -1, Streak: streak}
	g.Res[Gold] = 2 + d
	switch h[0] % 4 {
	case 0:
		g.Res[Wood] = 10 + 5*d
	case 1:
		g.Res[Stone] = 6 + 3*d
	case 2:
		g.Res[Food] = 10 + 5*d
	default:
		g.Crop = int(h[1]) % numCrops
		g.Units = 2 + d/2
	}
	if streak == ChestStreakCycle {
		g.Res[Gold] += 15
		g.Res[Wood] += 20
		g.Res[Stone] += 10
	}
	if h[2]%20 == 0 {
		g.Lucky = true
		g.Res[Gold] += 20
	}
	return g
}

// describe lists the gift in words, e.g. "9 stone, 3 gold, 2 wheat".
func (g ChestGift) describe() string {
	s := ""
	for _, r := range []int{Wood, Stone, Food, Gold} {
		if g.Res[r] > 0 {
			if s != "" {
				s += ", "
			}
			s += i64(g.Res[r]) + " " + resNames[r]
		}
	}
	if g.Crop >= 0 {
		s += ", " + i64(g.Units) + " " + crops[g.Crop].Name
	}
	if g.Lucky {
		s += " (lucky!)"
	}
	return s
}

// chestStreakFor is the streak day the chest would give if opened now.
func chestStreakFor(v *Villager, today int64) int {
	if v.ChestDay == today-1 {
		return v.ChestStreak%ChestStreakCycle + 1
	}
	return 1
}

func (v *Villager) chestReady(now time.Time) bool { return v.ChestDay != dayOf(now) }

// chestShown is the streak day to show: the next one if the chest is ready,
// otherwise the one opened today.
func chestShown(v *Villager, now time.Time) int {
	if v.chestReady(now) {
		return chestStreakFor(v, dayOf(now))
	}
	return v.ChestStreak
}

// OpenChest opens today's chest by your house. Produce goes into your depot;
// if it is full, the produce is cooked into food instead.
func OpenChest(cur realm) string {
	v := mustVillager(caller())
	now := time.Now()
	rollDay(now)
	is := mustBeHome(v)
	if dist(v.IX, v.IY, isleChestX, isleChestY) > BuildReach {
		panic("walk up to your chest by the house")
	}
	today := dayOf(now)
	if v.ChestDay == today {
		panic("you already opened today's chest; it refills at 00:00 UTC")
	}
	streak := chestStreakFor(v, today)
	g := chestRoll(v.Addr, today, streak)
	for r := 0; r < numRes; r++ {
		v.Res[r] += g.Res[r]
	}
	if g.Crop >= 0 {
		if is.stored()+g.Units <= depotCap[is.DepotLevel] {
			is.Produce[g.Crop] += g.Units
		} else {
			v.Res[Food] += g.Units * crops[g.Crop].FoodValue
		}
	}
	v.ChestDay, v.ChestStreak = today, streak
	g.Summary = g.describe()
	v.LastChest = g.Summary
	chain.Emit("OpenChest", "villager", v.Addr.String(), "streak", strconv.Itoa(streak), "gift", g.Summary)
	return "Day " + strconv.Itoa(streak) + " chest: " + g.Summary
}
