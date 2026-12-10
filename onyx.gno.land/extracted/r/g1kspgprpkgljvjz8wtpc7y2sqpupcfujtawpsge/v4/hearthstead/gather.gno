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
	planted    = map[int]bool{}      // tiles where villagers planted a tree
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

// Stamina each kind of work costs.
const (
	ChopStamina   = 3
	MineStamina   = 4
	ForageStamina = 2
)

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
	if !isTree(x, y) {
		panic("there is no tree at " + coordName(x, y))
	}
	if treeStage(x, y, now) < 2 {
		until := stumps[key(x, y)]
		panic("this tree is regrowing (" + dur(until.Sub(now)) + " left)")
	}
	spendStamina(v, ChopStamina, now)

	bp := int64(25*minInt(countNear(Sawmill, v.X, v.Y, BoostRadius), 2)) + toolBoostPct(v.Tools[ToolAxe])
	if landmarkOnTile(x, y, TForest) == LAncientOak {
		bp += 30
	}
	wood := int64(10) * (100 + bp) / 100
	wood = wood * seasonPct(Woodcutting, now) / 100
	wood = wood * v.strPct() / 100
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
	gainXP(v, SkillStr, 3)
	taskTick(v, TaskChop, 1, now)
	stumps[key(x, y)] = now.Add(RegrowTime)
	// one tree in three drops a sapling you can plant on your own land
	sapling := hash32(x, y, int(now.Unix()/60))%3 == 0
	if sapling {
		v.Saplings++
	}
	chain.Emit("Chop", "villager", v.Addr.String(), "x", strconv.Itoa(x), "y", strconv.Itoa(y), "wood", i64(wood), "sapling", jsonBool(sapling))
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
	spendStamina(v, MineStamina, now)

	isGoldVein := landmarkOnTile(x, y, TMountain) == LGoldVein
	bp := int64(25*minInt(countNear(Quarry, v.X, v.Y, BoostRadius), 2)) + toolBoostPct(v.Tools[ToolPickaxe])
	if isGoldVein {
		bp += 30
	}
	stone := int64(8) * (100 + bp) / 100
	stone = stone * seasonPct(Quarrying, now) / 100
	stone = stone * v.strPct() / 100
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
	gainXP(v, SkillStr, 4)
	taskTick(v, TaskMine, 1, now)
	minedRocks[key(x, y)] = now.Add(RegrowTime)
	chain.Emit("Mine", "villager", v.Addr.String(), "x", strconv.Itoa(x), "y", strconv.Itoa(y), "stone", i64(stone), "iron", i64(iron))
	return stone, iron
}

// isTree reports whether a tree grows on (x, y): forest, or one somebody planted.
func isTree(x, y int) bool { return terrainAt(x, y) == TForest || planted[key(x, y)] }

const maxPlanted = 3000

// PlantTree plants one of your saplings on grass on your own land. It grows
// into a full tree in RegrowTime, and then it can be chopped like any other.
func PlantTree(cur realm, x, y int) {
	v := mustVillager(caller())
	now := time.Now()
	if v.Saplings <= 0 {
		panic("you have no sapling: chopping trees sometimes drops one")
	}
	mustOwnTile(v, x, y, "plant a tree")
	if dist(v.X, v.Y, x, y) > BuildReach {
		panic("stand within " + strconv.Itoa(BuildReach) + " tiles to plant a tree")
	}
	if t := terrainAt(x, y); t != TGrass && t != TFlowers {
		panic("trees go on grass")
	}
	if planted[key(x, y)] {
		panic("a tree already grows there")
	}
	if p := parcelOf(v.Addr); p != nil && p.CampX == x && p.CampY == y {
		panic("your camp stands there")
	}
	if worldSolidAt(x, y) || islandOf(v.Addr).plotAt(x, y) != nil {
		panic("that tile is taken")
	}
	if len(planted) >= maxPlanted {
		panic("the island has all the trees it can hold")
	}
	v.Saplings--
	planted[key(x, y)] = true
	stumps[key(x, y)] = now.Add(RegrowTime)
	addRep(v, 2)
	chain.Emit("PlantTree", "villager", v.Addr.String(), "x", strconv.Itoa(x), "y", strconv.Itoa(y))
}

func plantedJSON() string {
	s := "["
	first := true
	for k := range planted {
		if !first {
			s += ","
		}
		first = false
		s += "[" + itoa(k%Span) + "," + itoa(k/Span) + "]"
	}
	return s + "]"
}
