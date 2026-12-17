package hearthstead

import (
	"chain"
	"strconv"
	"time"
)

// Workshop crafting, building parts, 4-tier functional tools, and Stone Manor
// upgrades. Keeps low-fee crypto UX by letting players craft any batch quantity
// in one tx and rewarding crafted parts with 2x building efficiency.

// Craftable building & tool components.
const (
	PartPlanks = iota
	PartBricks
	PartNails
	numParts
)

var partNames = [numParts]string{"planks", "bricks", "nails"}
var partEmoji = [numParts]string{"🪵", "🧱", "🔩"}

func partByName(s string) (int, bool) {
	for i, n := range partNames {
		if equalFold(n, s) {
			return i, true
		}
	}
	return 0, false
}

// Functional upgradeable tools (each has tiers 0..4).
const (
	ToolAxe = iota
	ToolPickaxe
	ToolHoe
	ToolRod
	numToolKinds
)

var funcToolNames = [numToolKinds]string{"axe", "pickaxe", "hoe", "rod"}
var funcToolEmoji = [numToolKinds]string{"🪓", "⛏️", "🌾", "🎣"}
var toolTierNames = [5]string{"Bare hands", "Wooden", "Stone", "Iron", "Golden"}
var toolTierBoost = [5]int64{0, 20, 45, 75, 110}

// Dynamic blade colours rendered on the map avatar by real tool tier!
var toolTierBladeColors = [5]string{
	"#cfd8dc", // tier 0 (cosmetic default)
	"#c08a50", // tier 1 wooden
	"#9aa5b1", // tier 2 stone
	"#e0f2fe", // tier 3 gleaming iron/steel
	"#ffd700", // tier 4 radiant gold
}

func funcToolByName(s string) (int, bool) {
	for i, n := range funcToolNames {
		if equalFold(n, s) || (i == ToolRod && equalFold(s, "fishing rod")) {
			return i, true
		}
	}
	return 0, false
}

func toolBoostPct(tier int) int64 {
	if tier < 0 || tier >= len(toolTierBoost) {
		return 0
	}
	return toolTierBoost[tier]
}

func toolBoostForJob(v *Villager, jobID int) int64 {
	if v == nil {
		return 0
	}
	switch jobID {
	case Woodcutting:
		return toolBoostPct(v.Tools[ToolAxe])
	case Quarrying:
		return toolBoostPct(v.Tools[ToolPickaxe])
	case Farming:
		return toolBoostPct(v.Tools[ToolHoe])
	case Fishing:
		return toolBoostPct(v.Tools[ToolRod])
	}
	return 0
}

// avatarToolTier maps a villager's equipped Look.Tool (1..4) to their real
// crafted tier (0..4) so upgraded tools shine visually on the map!
func avatarToolTier(v *Villager) int {
	if v == nil {
		return 0
	}
	switch v.Look.Tool {
	case 1:
		return v.Tools[ToolAxe]
	case 2:
		return v.Tools[ToolPickaxe]
	case 3:
		return v.Tools[ToolRod]
	case 4:
		return v.Tools[ToolHoe]
	}
	return 0
}

// Craft transforms raw Wood, Stone, and Iron into building/tool components in
// one single batch transaction:
//   - "planks": 3 wood -> 2 planks per batch
//   - "bricks": 3 stone -> 2 bricks per batch
//   - "nails":  2 iron + 1 wood -> 4 nails per batch
func Craft(cur realm, part string, batches int64) int64 {
	v := mustVillager(caller())
	now := time.Now()
	rollDay(now)
	p, ok := partByName(part)
	if !ok {
		panic("unknown part: choose planks, bricks or nails")
	}
	if batches <= 0 || batches > 500 {
		panic("batches must be between 1 and 500")
	}
	var made int64
	switch p {
	case PartPlanks:
		needW := 3 * batches
		if v.Res[Wood] < needW {
			panic("crafting " + i64(batches) + "x planks needs " + i64(needW) + " wood")
		}
		v.Res[Wood] -= needW
		made = 2 * batches
	case PartBricks:
		needS := 3 * batches
		if v.Res[Stone] < needS {
			panic("crafting " + i64(batches) + "x bricks needs " + i64(needS) + " stone")
		}
		v.Res[Stone] -= needS
		made = 2 * batches
	case PartNails:
		needI, needW := 2*batches, batches
		if v.Iron < needI {
			panic("crafting " + i64(batches) + "x nails needs " + i64(needI) + " iron")
		}
		if v.Res[Wood] < needW {
			panic("crafting " + i64(batches) + "x nails needs " + i64(needW) + " wood")
		}
		v.Iron -= needI
		v.Res[Wood] -= needW
		made = 4 * batches
	}
	v.Parts[p] += made
	chain.Emit("Craft", "villager", v.Addr.String(), "part", partNames[p], "made", i64(made))
	return made
}

type toolRecipe struct {
	Planks int64
	Bricks int64
	Nails  int64
	Hearth int64
	MinRep int64
}

var toolRecipes = [5]toolRecipe{
	{},
	{Planks: 4, Hearth: 5},              // Tier 1 Wooden (+20%)
	{Planks: 4, Bricks: 6, Hearth: 15},  // Tier 2 Stone (+45%)
	{Planks: 4, Nails: 6, Hearth: 35},   // Tier 3 Iron (+75%)
	{Nails: 8, Hearth: 90, MinRep: 200}, // Tier 4 Golden (+110%, Mason)
}

// CraftTool upgrades your axe, pickaxe, hoe, or rod by 1 tier (Wooden -> Stone
// -> Iron -> Golden), boosting gathering/farming yields and updating your
// pixel-art tool blade colour on the map.
func CraftTool(cur realm, tool string) int {
	v := mustVillager(caller())
	now := time.Now()
	rollDay(now)
	tk, ok := funcToolByName(tool)
	if !ok {
		panic("unknown tool: choose axe, pickaxe, hoe or rod")
	}
	curTier := v.Tools[tk]
	if curTier >= 4 {
		panic("your " + funcToolNames[tk] + " is already Golden (max tier)")
	}
	next := curTier + 1
	rec := toolRecipes[next]
	if v.Rep < rec.MinRep {
		panic(toolTierNames[next] + " tools need the rank " + rankOf(rec.MinRep) + " (" + i64(rec.MinRep) + " rep)")
	}
	if v.Parts[PartPlanks] < rec.Planks {
		panic("needs " + i64(rec.Planks) + " planks (you have " + i64(v.Parts[PartPlanks]) + ")")
	}
	if v.Parts[PartBricks] < rec.Bricks {
		panic("needs " + i64(rec.Bricks) + " bricks (you have " + i64(v.Parts[PartBricks]) + ")")
	}
	if v.Parts[PartNails] < rec.Nails {
		panic("needs " + i64(rec.Nails) + " nails (you have " + i64(v.Parts[PartNails]) + ")")
	}
	if v.Res[Gold] < rec.Hearth {
		panic("needs " + i64(rec.Hearth) + " HEARTH (you have " + i64(v.Res[Gold]) + ")")
	}
	v.Parts[PartPlanks] -= rec.Planks
	v.Parts[PartBricks] -= rec.Bricks
	v.Parts[PartNails] -= rec.Nails
	v.Res[Gold] -= rec.Hearth
	treasury[Gold] += rec.Hearth
	v.Tools[tk] = next
	// Auto-equip the newly crafted tool visually on the villager's sprite.
	lookMap := [numToolKinds]int{ToolAxe: 1, ToolPickaxe: 2, ToolRod: 3, ToolHoe: 4}
	v.Look.Tool = lookMap[tk]
	addRep(v, int64(next)*10)
	chain.Emit("CraftTool", "villager", v.Addr.String(), "tool", funcToolNames[tk], "tier", strconv.Itoa(next))
	return next
}

// DeliverPart supplies crafted building parts to an open construction site for
// 2x material efficiency and +50% bonus reputation:
//   - 1 Plank -> 3 Wood credit
//   - 1 Brick -> 3 Stone credit
//   - 1 Nail  -> 2 Stone (or 2 Wood if stone is full) credit
func DeliverPart(cur realm, site int, part string, qty int64) {
	v := mustVillager(caller())
	now := time.Now()
	rollDay(now)
	sweep(now)
	s, _ := findSite(site)
	if s == nil {
		panic("no open construction site #" + strconv.Itoa(site))
	}
	p, ok := partByName(part)
	if !ok {
		panic("part must be planks, bricks or nails")
	}
	if qty <= 0 {
		panic("quantity must be positive")
	}
	if v.Parts[p] < qty {
		panic("you only have " + i64(v.Parts[p]) + " " + partNames[p])
	}
	var targetRes int
	var unitCredit int64
	switch p {
	case PartPlanks:
		targetRes, unitCredit = Wood, 3
	case PartBricks:
		targetRes, unitCredit = Stone, 3
	case PartNails:
		unitCredit = 2
		if s.Need[Stone]-s.Paid[Stone] > 0 {
			targetRes = Stone
		} else {
			targetRes = Wood
		}
	}
	left := s.Need[targetRes] - s.Paid[targetRes]
	if left <= 0 {
		panic("this site needs no more " + resNames[targetRes])
	}
	maxQty := (left + unitCredit - 1) / unitCredit
	if qty > maxQty {
		panic("this site needs at most " + i64(maxQty) + " " + partNames[p])
	}
	credit := qty * unitCredit
	if credit > left {
		credit = left
	}
	v.Parts[p] -= qty
	v.Given[targetRes] += credit
	s.Paid[targetRes] += credit
	s.LastPay = now
	rep := credit * repPerUnit[targetRes] * 150 / 100
	if !v.walking(now) && countNear(Chapel, v.X, v.Y, BoostRadius*2) > 0 {
		rep = rep * 110 / 100
	}
	if festivalActive(now) {
		rep = rep * 125 / 100
	}
	addRep(v, rep)
	if _, seen := s.Rep[v.Addr]; !seen {
		s.Order = append(s.Order, v.Addr)
	}
	s.Rep[v.Addr] += rep
	chain.Emit("DeliverPart", "site", strconv.Itoa(s.ID), "villager", v.Addr.String(), "part", partNames[p], "qty", i64(qty))
	if s.Paid.Covers(s.Need) {
		complete(s, now)
	}
}

const (
	ManorPlanks int64 = 6
	ManorBricks int64 = 6
	ManorNails  int64 = 4
	ManorHearth int64 = 20
	ManorRep    int64 = 60
)

// UpgradeHouse upgrades a finished House (Tier 0) into a Stone Manor (Tier 1)
// using crafted parts + HEARTH, adding +4 town population and a grand Manor
// sprite on the map.
func UpgradeHouse(cur realm, buildingID int) {
	v := mustVillager(caller())
	now := time.Now()
	rollDay(now)
	if buildingID < 1 || buildingID > len(buildings) {
		panic("no such building")
	}
	b := buildings[buildingID-1]
	if b.Kind != House {
		panic("only Houses can be upgraded into Manors")
	}
	if b.Tier >= 1 {
		panic("this House is already a Stone Manor")
	}
	if v.Parts[PartPlanks] < ManorPlanks {
		panic("needs " + i64(ManorPlanks) + " planks")
	}
	if v.Parts[PartBricks] < ManorBricks {
		panic("needs " + i64(ManorBricks) + " bricks")
	}
	if v.Parts[PartNails] < ManorNails {
		panic("needs " + i64(ManorNails) + " nails")
	}
	if v.Res[Gold] < ManorHearth {
		panic("needs " + i64(ManorHearth) + " HEARTH")
	}
	v.Parts[PartPlanks] -= ManorPlanks
	v.Parts[PartBricks] -= ManorBricks
	v.Parts[PartNails] -= ManorNails
	v.Res[Gold] -= ManorHearth
	treasury[Gold] += ManorHearth
	b.Tier = 1
	manors++
	addRep(v, ManorRep)
	logEvent(v.Name + " upgraded House #" + strconv.Itoa(b.ID) + " at " + coordName(b.X, b.Y) + " into a Stone Manor!")
	chain.Emit("UpgradeHouse", "villager", v.Addr.String(), "building", strconv.Itoa(b.ID))
	checkLevel()
}
