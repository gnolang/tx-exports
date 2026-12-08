package hearthstead

import (
	"chain"
	"strconv"
	"time"
)

// Interactive resource gathering directly from the 128x128 world map:
//   - Chop(x, y): fells a real forest tree into your inventory (wood); the
//     tile visually turns into a tree stump -> young sapling -> full tree
//     over RegrowTime (2h), with automatic lazy pruning for bounded storage.
//   - Mine(x, y): chips stone & Iron ore from a mountain tile (plus bonus
//     HEARTH at a Gold Vein!), showing a mined glint while regenerating.

const (
	GatherReach = 2
	RegrowTime  = 2 * time.Hour
)

var (
	stumps     = map[int]time.Time{} // forest tile key -> full regrow timestamp
	minedRocks = map[int]time.Time{} // mountain tile key -> full regen timestamp
)

func pruneNodes(now time.Time) {
	if len(stumps) > 64 {
		for k, until := range stumps {
			if !now.Before(until) {
				delete(stumps, k)
			}
		}
	}
	if len(minedRocks) > 64 {
		for k, until := range minedRocks {
			if !now.Before(until) {
				delete(minedRocks, k)
			}
		}
	}
}

// treeStage returns 0 (fresh stump), 1 (young sapling), or 2 (full grown tree).
func treeStage(x, y int, now time.Time) int {
	until, ok := stumps[key(x, y)]
	if !ok || !now.Before(until) {
		return 2
	}
	if until.Sub(now)*2 <= RegrowTime {
		return 1
	}
	return 0
}

func rockMined(x, y int, now time.Time) bool {
	until, ok := minedRocks[key(x, y)]
	return ok && now.Before(until)
}

func spendEnergy(v *Villager, now time.Time) {
	if v.energyLeft(now) <= 0 {
		panic("you are out of daily energy (" + strconv.Itoa(v.maxEnergy()) + "/day); rest until 00:00 UTC or UpgradeEnergy")
	}
	today := dayOf(now)
	if v.EnergyDay != today {
		v.EnergyDay = today
		v.EnergyUsed = 0
	}
	v.EnergyUsed++
}

// Chop fells a forest tree at (x, y) within GatherReach, placing wood into
// your inventory (boosted by your Axe tier, Sawmills, and Ancient Oaks) and
// turning the tile into a regrowing stump on the live map.
func Chop(cur realm, x, y int) int64 {
	v := mustVillager(caller())
	mustBeInValley(v)
	now := time.Now()
	rollDay(now)
	pruneNodes(now)
	if v.Job != noJob {
		panic("you are at work; collect first")
	}
	if v.walking(now) {
		panic("you are still walking: you arrive in " + dur(v.ArriveAt.Sub(now)))
	}
	if !inWorld(x, y) {
		panic("that is outside the world")
	}
	if dist(v.X, v.Y, x, y) > GatherReach {
		panic("stand within " + strconv.Itoa(GatherReach) + " tiles of the tree to chop")
	}
	if terrainAt(x, y) != TForest {
		panic("there is no forest tree at " + coordName(x, y))
	}
	if treeStage(x, y, now) < 2 {
		until := stumps[key(x, y)]
		panic("this tree is regrowing (" + dur(until.Sub(now)) + " left)")
	}
	spendEnergy(v, now)

	bp := int64(25*minInt(countNear(Sawmill, v.X, v.Y, BoostRadius), 2)) + toolBoostPct(v.Tools[ToolAxe])
	if landmarkOnTile(x, y, TForest) == LAncientOak {
		bp += 30
	}
	wood := int64(10) * (100 + bp) / 100
	wood = wood * seasonPct(Woodcutting, now) / 100
	if festivalActive(now) {
		wood = wood * 125 / 100
	}
	if isHungry(now) {
		wood = wood * 80 / 100
	}
	if wood < 1 {
		wood = 1
	}
	v.Res[Wood] += wood
	v.TreesChopped++
	taskTick(v, TaskChop, 1, now)
	stumps[key(x, y)] = now.Add(RegrowTime)
	chain.Emit("Chop", "villager", v.Addr.String(), "x", strconv.Itoa(x), "y", strconv.Itoa(y), "wood", i64(wood))
	return wood
}

// Mine extracts Stone and Iron ore from a mountain tile (x, y) within
// GatherReach, boosted by your Pickaxe tier, Quarries, and Gold Veins.
func Mine(cur realm, x, y int) (int64, int64) {
	v := mustVillager(caller())
	mustBeInValley(v)
	now := time.Now()
	rollDay(now)
	pruneNodes(now)
	if v.Job != noJob {
		panic("you are at work; collect first")
	}
	if v.walking(now) {
		panic("you are still walking: you arrive in " + dur(v.ArriveAt.Sub(now)))
	}
	if !inWorld(x, y) {
		panic("that is outside the world")
	}
	if dist(v.X, v.Y, x, y) > GatherReach {
		panic("stand within " + strconv.Itoa(GatherReach) + " tiles of the mountain to mine")
	}
	if terrainAt(x, y) != TMountain {
		panic("there is no mountain rock at " + coordName(x, y))
	}
	if rockMined(x, y, now) {
		until := minedRocks[key(x, y)]
		panic("this vein is regenerating (" + dur(until.Sub(now)) + " left)")
	}
	spendEnergy(v, now)

	isGoldVein := landmarkOnTile(x, y, TMountain) == LGoldVein
	bp := int64(25*minInt(countNear(Quarry, v.X, v.Y, BoostRadius), 2)) + toolBoostPct(v.Tools[ToolPickaxe])
	if isGoldVein {
		bp += 30
	}
	stone := int64(8) * (100 + bp) / 100
	stone = stone * seasonPct(Quarrying, now) / 100
	if festivalActive(now) {
		stone = stone * 125 / 100
	}
	if isHungry(now) {
		stone = stone * 80 / 100
	}
	if stone < 1 {
		stone = 1
	}
	iron := int64(3 + v.Tools[ToolPickaxe])
	if isGoldVein {
		iron += 2
		v.Res[Gold] += 2
	}
	v.Res[Stone] += stone
	v.Iron += iron
	v.RocksMined++
	taskTick(v, TaskMine, 1, now)
	minedRocks[key(x, y)] = now.Add(RegrowTime)
	chain.Emit("Mine", "villager", v.Addr.String(), "x", strconv.Itoa(x), "y", strconv.Itoa(y), "stone", i64(stone), "iron", i64(iron))
	return stone, iron
}
