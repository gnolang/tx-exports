package hearthstead

import (
	"chain"
	"strconv"
	"strings"
	"time"
)

// Deephollow is Hearthstead's shared 2D side-view underground & block-building
// world (160x72 blocks) that lives in the same Gno realm alongside the valley.
//
// Terrain (rolling grass hills, trees, dirt, stone, caverns, coal/iron/gold and
// glowing hearthstone veins) is deterministically generated from pure integer
// math; only player-modified blocks are stored in sparse deepEdits. Every dig
// and block placement updates the villager's real Wood, Stone, Iron, and Gold
// balances so Deephollow connects directly with Hearthstead's village economy.

const (
	DeepW         = 160
	DeepH         = 72
	DeepSpawnX    = 80
	MaxDeepEdits  = 4000
	MaxDeepBatch  = 40
	MaxDeepKills  = 15 // max rewarded monster defeats per UTC day
)

// Side-view block IDs (shared identically with client/deep.js via data.js).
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
}

// Survival monster kinds in Deephollow.
const (
	MobSlime = iota
	MobShadow
	MobGolem
	numMobKinds
)

var mobNames = [numMobKinds]string{"Moss Slime", "Cave Shadow", "Stone Golem"}

var (
	deepEdits = map[int]int{} // y*DeepW + x -> block kind
	deepOrder []int           // deterministic iteration order for API & SVG
	deepKills = map[address]int{}
	deepDay   int64 = -1
)

func deepKey(x, y int) int { return y*DeepW + x }

func inDeep(x, y int) bool { return x >= 0 && x < DeepW && y >= 0 && y < DeepH }

// deepSurfaceY computes the deterministic surface elevation for column x
// using pure integer math (bit-identical in client/deep.js).
func deepSurfaceY(x int) int {
	// Keep a gentle flat meadow right around spawn (74..86) for the starter cabin.
	base := 26
	// Integer wave built from two coarse hashes linearly interpolated.
	x1 := x >> 3
	f1 := x & 7
	h1a := int(hash32(x1, 0, worldSeed+71)%9) - 4
	h1b := int(hash32(x1+1, 0, worldSeed+71)%9) - 4
	w1 := (h1a*(8-f1) + h1b*f1) / 8

	x2 := x >> 2
	f2 := x & 3
	h2a := int(hash32(x2, 1, worldSeed+73)%5) - 2
	h2b := int(hash32(x2+1, 1, worldSeed+73)%5) - 2
	w2 := (h2a*(4-f2) + h2b*f2) / 4

	y := base + w1 + w2
	if x >= 74 && x <= 86 {
		// Smoothly flatten spawn clearing to y = 26
		y = 26
	}
	if y < 18 {
		y = 18
	}
	if y > 34 {
		y = 34
	}
	return y
}

// deepTreeAt reports whether column x has a natural surface tree and its trunk height.
func deepTreeAt(x int) (bool, int) {
	if x < 4 || x > DeepW-5 || (x >= 73 && x <= 87) {
		return false, 0
	}
	// Minimum 5-tile spacing by picking local maxima of a hash
	h := hash32(x, 9, worldSeed+83)
	if h%7 != 0 {
		return false, 0
	}
	for dx := -3; dx <= 3; dx++ {
		if dx != 0 && hash32(x+dx, 9, worldSeed+83)%7 == 0 && dx < 0 {
			return false, 0
		}
	}
	return true, 4 + int(h>>4)%3
}

// deepGenTile returns the base procedural block at (x, y) before player edits.
func deepGenTile(x, y int) int {
	if !inDeep(x, y) {
		return DeepBedrock
	}
	if y >= DeepH-2 {
		return DeepBedrock
	}
	// Cozy starter shelter right at spawn (x=76..84, ground y=26)
	if x >= 76 && x <= 84 && y >= 21 && y <= 26 {
		if y == 26 {
			return DeepPlanks
		}
		if y == 21 {
			return DeepPlanks
		}
		if (x == 76 || x == 84) && y >= 22 && y <= 25 {
			if y == 25 || y == 24 {
				return DeepDoor
			}
			return DeepLog
		}
		if y == 23 && (x == 78 || x == 82) {
			return DeepGlass
		}
		if y == 24 && (x == 77 || x == 83) {
			return DeepTorch
		}
		if y == 25 && x == 80 {
			return DeepBench
		}
		return DeepAir
	}

	surf := deepSurfaceY(x)
	if y < surf {
		// Check nearby surface trees (trunk and 3x2 / 5x2 leaf crown)
		if has, th := deepTreeAt(x); has {
			if y >= surf-th && y < surf {
				return DeepLog
			}
		}
		for tx := x - 2; tx <= x+2; tx++ {
			has, th := deepTreeAt(tx)
			if !has {
				continue
			}
			ts := deepSurfaceY(tx)
			top := ts - th
			dx := abs(x - tx)
			if y == top-2 && dx <= 1 {
				return DeepLeaves
			}
			if (y == top-1 || y == top) && dx <= 2 {
				return DeepLeaves
			}
		}
		return DeepAir
	}
	if y == surf {
		return DeepGrass
	}
	depth := y - surf
	if depth <= 3+int(hash32(x, 3, worldSeed+79)%2) {
		return DeepDirt
	}

	// Carve natural underground caverns below depth 7 using smooth cell noise
	if depth >= 7 && y < DeepH-4 {
		cx, cy := x>>2, y>>2
		fx, fy := x&3, y&3
		c00 := int(hash32(cx, cy, worldSeed+91) % 100)
		c10 := int(hash32(cx+1, cy, worldSeed+91) % 100)
		c01 := int(hash32(cx, cy+1, worldSeed+91) % 100)
		c11 := int(hash32(cx+1, cy+1, worldSeed+91) % 100)
		top := (c00*(4-fx) + c10*fx) / 4
		bot := (c01*(4-fx) + c11*fx) / 4
		v := (top*(4-fy) + bot*fy) / 4
		if v > 69 {
			return DeepAir
		}
	}

	// Ore distribution by depth
	h := hash32(x, y, worldSeed+97) % 1000
	if depth >= 26 && h < 18 {
		return DeepCrystal
	}
	if depth >= 18 && h < 48 {
		return DeepGold
	}
	if depth >= 10 && h < 105 {
		return DeepIron
	}
	if depth >= 5 && h < 165 {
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
// 160x72 Deephollow side-view world in a single low-fee transaction (up to 40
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
			applyDeepMineReward(v, old)
			setDeepTile(x, y, DeepAir)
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

// DeepSlay records defeating a survival monster in Deephollow (0=Moss Slime,
// 1=Cave Shadow, 2=Stone Golem), awarding real loot up to MaxDeepKills/day.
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
	switch mobKind {
	case MobSlime:
		v.Res[Food] += 2
		v.Res[Gold] += 2
		addRep(v, 3)
	case MobShadow:
		v.Iron += 2
		v.Res[Gold] += 3
		addRep(v, 5)
	case MobGolem:
		v.Res[Stone] += 4
		v.Iron += 3
		v.Res[Gold] += 5
		addRep(v, 8)
	}
	chain.Emit("DeepSlay", "villager", v.Addr.String(), "mob", mobNames[mobKind])
}
