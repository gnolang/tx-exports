package hearthstead

import (
	"chain"
	"strconv"
	"strings"
	"time"
)

// Deephollow is the cave under the valley's mountains, entered by the old
// mine. It is seen from above like the valley: 96x96 tiles of rock with
// tunnels, halls and still pools carved by pure integer noise. Ores grow richer
// the further you dig from the ladder. Only tiles players change are stored
// (deepEdits). Every dig and every block placed changes the villager's real
// Wood, Stone, Iron and Gold, so the cave feeds the village economy.

const (
	DeepW        = 96
	DeepH        = 96
	DeepSpawnX   = 48 // the ladder down from the mine
	DeepSpawnY   = 88
	MaxDeepEdits = 4000
	MaxDeepBatch = 40
	MaxDeepKills = 15 // max rewarded monster defeats per UTC day
)

// Block IDs (shared with client/deep.js via data.js). Air is open floor;
// every solid block is a wall you can dig.
const (
	DeepAir = iota
	DeepGrass
	DeepDirt
	DeepStone
	DeepLog
	DeepLeaves
	DeepPlanks
	DeepCobble
	DeepBrick
	DeepCoal
	DeepIron
	DeepGold
	DeepCrystal
	DeepTorch
	DeepDoor
	DeepGlass
	DeepBench
	DeepBedrock
	DeepWater
	numDeepBlocks
)

type DeepBlockSpec struct {
	Name      string
	Solid     bool
	Light     int    // light level 0..15 emitted by block
	PlaceCost Bundle // cost to place (zero if dirt/surface-only)
	CostIron  int64
	Placeable bool
}

var deepBlockSpecs = [numDeepBlocks]DeepBlockSpec{
	{Name: "air", Solid: false},
	{Name: "grass", Solid: true},
	{Name: "dirt", Solid: true, Placeable: true},
	{Name: "stone", Solid: true, PlaceCost: Bundle{0, 1, 0, 0}, Placeable: true},
	{Name: "timber", Solid: true, PlaceCost: Bundle{2, 0, 0, 0}, Placeable: true},
	{Name: "leaves", Solid: false},
	{Name: "planks", Solid: true, PlaceCost: Bundle{1, 0, 0, 0}, Placeable: true},
	{Name: "cobble", Solid: true, PlaceCost: Bundle{0, 1, 0, 0}, Placeable: true},
	{Name: "brick", Solid: true, PlaceCost: Bundle{0, 2, 0, 0}, Placeable: true},
	{Name: "coal ore", Solid: true},
	{Name: "iron ore", Solid: true},
	{Name: "gold ore", Solid: true},
	{Name: "hearthstone", Solid: true, Light: 12},
	{Name: "torch", Solid: false, Light: 14, PlaceCost: Bundle{1, 0, 0, 0}, Placeable: true},
	{Name: "door", Solid: false, PlaceCost: Bundle{2, 0, 0, 0}, Placeable: true},
	{Name: "glass", Solid: true, PlaceCost: Bundle{0, 1, 0, 0}, Placeable: true},
	{Name: "workbench", Solid: false, PlaceCost: Bundle{3, 0, 0, 0}, Placeable: true},
	{Name: "bedrock", Solid: true},
	{Name: "water", Solid: true},
}

// Survival monster kinds in Deephollow.
const (
	MobWisp = iota
	MobRootling
	MobWarden
	numMobKinds
)

var mobNames = [numMobKinds]string{"Lantern Wisp", "Rootling", "Rime Warden"}

var (
	deepEdits = map[int]int{} // y*DeepW + x -> block kind
	deepOrder []int           // deterministic iteration order for API & SVG
	deepKills = map[address]int{}
	deepDay   int64 = -1
)

func deepKey(x, y int) int { return y*DeepW + x }

func inDeep(x, y int) bool { return x >= 0 && x < DeepW && y >= 0 && y < DeepH }

// deepDepth is how far (x, y) lies from the ladder; ores get richer with it.
func deepDepth(x, y int) int {
	dx, dy := abs(x-DeepSpawnX), abs(y-DeepSpawnY)
	if dx > dy {
		return dx
	}
	return dy
}

// deepGenTile returns the generated block at (x, y) before player edits. It
// must match client/deep.js exactly.
func deepGenTile(x, y int) int {
	if !inDeep(x, y) || x < 2 || y < 2 || x >= DeepW-2 || y >= DeepH-2 {
		return DeepBedrock
	}
	if k, ok := campTile(x, y); ok {
		return k
	}
	d := deepDepth(x, y)
	// the landing at the foot of the ladder, and the first tunnel north
	if d <= 3 || (abs(x-DeepSpawnX) <= 1 && y >= DeepSpawnY-10 && y <= DeepSpawnY) {
		return DeepAir
	}
	open := noiseP2(x, y, 3, worldSeed+91) > 600
	if r := noiseP2(x, y, 4, worldSeed+93); r > 490 && r < 534 {
		open = true // winding tunnels
	}
	if open {
		if d > 8 && noiseP2(x, y, 4, worldSeed+95) > 700 {
			return DeepWater
		}
		return DeepAir
	}
	h := hash32(x, y, worldSeed+97) % 1000
	if d >= 50 && h < 18 {
		return DeepCrystal
	}
	if d >= 34 && h < 48 {
		return DeepGold
	}
	if d >= 18 && h < 105 {
		return DeepIron
	}
	if d >= 6 && h < 165 {
		return DeepCoal
	}
	return DeepStone
}

func deepTileAt(x, y int) int {
	if !inDeep(x, y) {
		return DeepBedrock
	}
	if k, ok := deepEdits[deepKey(x, y)]; ok {
		return k
	}
	return deepGenTile(x, y)
}

func setDeepTile(x, y, k int) {
	id := deepKey(x, y)
	base := deepGenTile(x, y)
	if k == base {
		if _, ok := deepEdits[id]; ok {
			delete(deepEdits, id)
			for i, o := range deepOrder {
				if o == id {
					deepOrder[i] = deepOrder[len(deepOrder)-1]
					deepOrder = deepOrder[:len(deepOrder)-1]
					break
				}
			}
		}
		return
	}
	if _, ok := deepEdits[id]; !ok {
		if len(deepEdits) >= MaxDeepEdits {
			panic("Deephollow has reached its shared block edit limit")
		}
		deepOrder = append(deepOrder, id)
	}
	deepEdits[id] = k
}

// DeepEdit applies a semicolon-separated batch of "x,y,kind" edits to the shared
// 96x96 Deephollow cave in a single low-fee transaction (up to 40
// edits per call). Breaking blocks awards real Wood, Stone, Iron, and Gold;
// placing blocks deducts their real material cost.
func DeepEdit(cur realm, edits string) int {
	v := mustVillager(caller())
	now := time.Now()
	rollDay(now)
	edits = strings.TrimSpace(edits)
	if edits == "" {
		panic("no block edits provided")
	}
	parts := strings.Split(edits, ";")
	if len(parts) > MaxDeepBatch {
		panic("at most " + strconv.Itoa(MaxDeepBatch) + " block edits per transaction")
	}
	applied := 0
	for _, raw := range parts {
		raw = strings.TrimSpace(raw)
		if raw == "" {
			continue
		}
		fields := strings.Split(raw, ",")
		if len(fields) != 3 {
			panic("each edit must be x,y,kind")
		}
		x, err1 := strconv.Atoi(fields[0])
		y, err2 := strconv.Atoi(fields[1])
		nk, err3 := strconv.Atoi(fields[2])
		if err1 != nil || err2 != nil || err3 != nil {
			panic("invalid coordinates or block kind")
		}
		if !inDeep(x, y) {
			panic("coordinates outside Deephollow")
		}
		if nk < 0 || nk >= numDeepBlocks || nk == DeepBedrock {
			panic("invalid block kind")
		}
		old := deepTileAt(x, y)
		if old == nk {
			continue
		}
		if nk == DeepAir {
			// Dig / break block
			if old == DeepBedrock {
				panic("bedrock cannot be broken")
			}
			if old == DeepWater {
				panic("you cannot dig water")
			}
			applyDeepMineReward(v, old)
			setDeepTile(x, y, DeepAir)
			campFound(x, y, v, now)
			applied++
		} else {
			// Place block
			spec := deepBlockSpecs[nk]
			if !spec.Placeable {
				panic(spec.Name + " cannot be placed directly")
			}
			if old != DeepAir && old != DeepLeaves {
				panic("clear that tile before placing a block")
			}
			for r := 0; r < numRes; r++ {
				if v.Res[r] < spec.PlaceCost[r] {
					panic("placing " + spec.Name + " needs " + spec.PlaceCost.String())
				}
			}
			if v.Iron < spec.CostIron {
				panic("placing " + spec.Name + " needs " + i64(spec.CostIron) + " iron")
			}
			for r := 0; r < numRes; r++ {
				v.Res[r] -= spec.PlaceCost[r]
			}
			v.Iron -= spec.CostIron
			setDeepTile(x, y, nk)
			if spec.PlaceCost[Wood] > 0 || spec.PlaceCost[Stone] > 0 {
				taskTick(v, TaskPlace, 1, now)
			}
			applied++
		}
	}
	if applied > 0 {
		chain.Emit("DeepEdit", "villager", v.Addr.String(), "count", strconv.Itoa(applied))
	}
	return applied
}

func applyDeepMineReward(v *Villager, old int) {
	switch old {
	case DeepLog:
		v.Res[Wood] += 2
	case DeepPlanks:
		v.Res[Wood] += 1
	case DeepDoor:
		v.Res[Wood] += 2
	case DeepBench:
		v.Res[Wood] += 3
	case DeepTorch:
		v.Res[Wood] += 1
	case DeepStone, DeepCobble, DeepGlass:
		v.Res[Stone] += 1
	case DeepBrick:
		v.Res[Stone] += 2
	case DeepCoal:
		v.Res[Stone] += 2
		v.Res[Gold] += 1
	case DeepIron:
		v.Res[Stone] += 1
		v.Iron += 2
	case DeepGold:
		v.Res[Stone] += 1
		v.Res[Gold] += 3
		addRep(v, 2)
	case DeepCrystal:
		v.Res[Gold] += 6
		v.Iron += 2
		addRep(v, 5)
	case DeepLeaves:
		// small chance of apples/food handled cleanly without RNG abuse (no free farm)
	}
}

func rollDeepDay(now time.Time) {
	today := dayOf(now)
	if deepDay != today {
		deepDay = today
		deepKills = map[address]int{}
	}
}

func deepKillsOn(a address, now time.Time) int {
	if deepDay != dayOf(now) {
		return 0
	}
	return deepKills[a]
}

// DeepSlay records defeating a survival monster in Deephollow (0=Lantern Wisp,
// 1=Rootling, 2=Rime Warden), awarding real loot up to MaxDeepKills/day.
func DeepSlay(cur realm, mobKind int) {
	v := mustVillager(caller())
	now := time.Now()
	rollDay(now)
	rollDeepDay(now)
	if mobKind < 0 || mobKind >= numMobKinds {
		panic("unknown creature")
	}
	if deepKills[v.Addr] >= MaxDeepKills {
		panic("you already claimed today's creature bounty (" + strconv.Itoa(MaxDeepKills) + "/day)")
	}
	deepKills[v.Addr]++
	// fighting makes you stronger and quicker: the bigger the creature, the more
	gainXP(v, SkillStr, int64(4+3*mobKind))
	gainXP(v, SkillAgi, int64(3+2*mobKind))
	switch mobKind {
	case MobWisp:
		v.Res[Food] += 2
		v.Res[Gold] += 2
		addRep(v, 3)
	case MobRootling:
		v.Iron += 2
		v.Res[Gold] += 3
		addRep(v, 5)
	case MobWarden:
		v.Res[Stone] += 4
		v.Iron += 3
		v.Res[Gold] += 5
		addRep(v, 8)
	}
	chain.Emit("DeepSlay", "villager", v.Addr.String(), "mob", mobNames[mobKind])
}
