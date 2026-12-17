package hearthstead

import (
	"strconv"
	"strings"
	"testing"
)

// TestExportClient prints one CLIENT|<json> line that tools/export-client.mjs
// turns into client/data.js: the world, sprites, palettes and avatar layers
// exactly as the realm computes them, so the web client draws the same game.

func jsonStr(s string) string { return strconv.Quote(s) }

func jsonStrList(list []string) string {
	q := make([]string, len(list))
	for i, s := range list {
		q[i] = jsonStr(s)
	}
	return "[" + strings.Join(q, ",") + "]"
}

func jsonColorMap(m map[byte]string) string {
	var parts []string
	for c := 0; c < 256; c++ {
		if v, ok := m[byte(c)]; ok {
			parts = append(parts, jsonStr(string([]byte{byte(c)}))+":"+jsonStr(v))
		}
	}
	return "{" + strings.Join(parts, ",") + "}"
}

func TestExportClient(t *testing.T) {
	reset()
	var sb strings.Builder
	sb.WriteString(`{"world":{"w":` + itoa(WorldW) + `,"h":` + itoa(WorldH) + `,"terrain":"`)
	// Batch-lattice terrain generation across 128x128 (bit-identical to terrainAt,
	// ~20x faster so gno test completes quickly).
	const (
		e1w = WorldW/16 + 1
		e2w = WorldW/8 + 1
		rw  = WorldW/32 + 1
	)
	latE1 := buildLattice(0, 0, e1w, e1w, worldSeed)
	latE2 := buildLattice(0, 0, e2w, e2w, worldSeed+1)
	latR := buildLattice(0, 0, rw, rw, worldSeed+2)
	latM := buildLattice(0, 0, e2w, e2w, worldSeed+3)

	land := make([]byte, 0, WorldW*WorldH)
	for y := 0; y < WorldH; y++ {
		for x := 0; x < WorldW; x++ {
			e1 := sampleLattice(latE1, e1w, 0, 0, x, y, 4)
			e2 := sampleLattice(latE2, e2w, 0, 0, x, y, 3)
			elev := classifyElev(x, y, (2*e1+e2)/3)
			var tr int
			switch {
			case elev < 330:
				tr = TWater
			case elev > 700:
				tr = TMountain
			default:
				rv := sampleLattice(latR, rw, 0, 0, x, y, 5)
				if rv > 496 && rv < 528 {
					tr = TWater
				} else if elev < 370 {
					tr = TSand
				} else {
					m := sampleLattice(latM, e2w, 0, 0, x, y, 3)
					if abs(x-WorldW/2) < 6 && abs(y-WorldH/2) < 6 {
						m -= 220
					}
					if m > 585 {
						tr = TForest
					} else if hash32(x, y, worldSeed+4)%23 == 0 {
						tr = TFlowers
					} else {
						tr = TGrass
					}
				}
			}
			sb.WriteByte(byte('0' + tr))
			land = append(land, byte('0'+landmarkOnTile(x, y, tr)))
		}
	}
	sb.WriteString(`","landmarks":"` + string(land) + `","terrainNames":` + jsonStrList(terrainNames[:]) + `,"landmarkNames":` + jsonStrList(landmarkNames[:]) + `}`)

	sb.WriteString(`,"sprites":{`)
	for i, name := range allSpriteNames() {
		if i > 0 {
			sb.WriteString(",")
		}
		sb.WriteString(jsonStr(name) + ":" + jsonStrList(spriteRows(name)))
	}
	sb.WriteString(`}`)

	sb.WriteString(`,"palettes":{`)
	first := true
	for era := 1; era <= 4; era++ {
		for s := 0; s < numSeasons; s++ {
			if !first {
				sb.WriteString(",")
			}
			first = false
			sb.WriteString(`"` + itoa(era) + `-` + itoa(s) + `":` + jsonColorMap(paletteFor(era, s, false)))
		}
	}
	sb.WriteString(`}`)

	var kindNames, kindSprites []string
	var kindCosts []string
	for _, k := range kinds {
		kindNames = append(kindNames, k.Name)
		kindSprites = append(kindSprites, kindSpriteName(k.ID))
		kindCosts = append(kindCosts, "["+i64(k.Cost[0])+","+i64(k.Cost[1])+","+i64(k.Cost[2])+","+i64(k.Cost[3])+"]")
	}
	sb.WriteString(`,"kinds":{"names":` + jsonStrList(kindNames) + `,"sprites":` + jsonStrList(kindSprites) + `,"costs":[` + strings.Join(kindCosts, ",") + `]}`)

	var cropList []string
	for _, c := range crops {
		cropList = append(cropList, `{"name":`+jsonStr(c.Name)+`,"seedRes":`+itoa(c.SeedRes)+`,"seedCost":`+i64(c.SeedCost)+`,"growSec":`+i64(int64(c.GrowTime.Seconds()))+`,"units":`+i64(c.Units)+`,"food":`+i64(c.FoodValue)+`,"gold":`+i64(c.GoldValue)+`,"rep":`+i64(c.Rep)+`,"sprite":`+jsonStr(c.Name)+`}`)
	}
	sb.WriteString(`,"crops":[` + strings.Join(cropList, ",") + `]`)

	// Farms: plot prices, depot sizes and how land rises from the sea.
	var plotPrices, caps, upgrades []string
	for _, c := range plotCosts {
		plotPrices = append(plotPrices, i64(c))
	}
	for l := range depotCap {
		caps = append(caps, i64(depotCap[l]))
		u := depotUpgrade[l]
		upgrades = append(upgrades, "["+i64(u[0])+","+i64(u[1])+","+i64(u[2])+","+i64(u[3])+"]")
	}
	sb.WriteString(`,"island":{"cell":` + itoa(CellSize) + `,"span":` + itoa(Span) + `,"price":` + i64(LandPrice) + `,"coast":` + itoa(coastBand) + `,"order":` + jsonIntList(cellOrderList()) + `,"stamina":` + itoa(staminaMax) +
		`,"plotCosts":[` + strings.Join(plotPrices, ",") + `],"depotCap":[` + strings.Join(caps, ",") + `],"depotUpgrade":[` + strings.Join(upgrades, ",") + `],"basePlots":` + itoa(BasePlots) + `}`)
	var blocks []string
	for _, b := range blockSpecs {
		blocks = append(blocks, `{"name":`+strconv.Quote(b.Name)+`,"cost":[`+i64(b.Cost[0])+","+i64(b.Cost[1])+","+i64(b.Cost[2])+","+i64(b.Cost[3])+`],"solid":`+jsonBool(b.Solid)+`,"light":`+jsonBool(b.Light)+`,"bridge":`+jsonBool(b.Bridge)+`}`)
	}
	sb.WriteString(`,"blocks":{"kinds":[` + strings.Join(blocks, ",") + `],"max":` + itoa(MaxBlocks) + `,"valleyMax":` + itoa(MaxValleyBlocks) + `,"ownValleyMax":` + itoa(MaxOwnValleyBlocks) + `}`)

	var recipes []string
	for tier := 1; tier <= 4; tier++ {
		rc := toolRecipes[tier]
		recipes = append(recipes, `{"planks":`+i64(rc.Planks)+`,"bricks":`+i64(rc.Bricks)+`,"nails":`+i64(rc.Nails)+`,"gold":`+i64(rc.Hearth)+`,"rep":`+i64(rc.MinRep)+`}`)
	}
	sb.WriteString(`,"craft":{"parts":` + jsonStrList(partNames[:]) + `,"tools":` + jsonStrList(funcToolNames[:]) +
		`,"tiers":` + jsonStrList(toolTierNames[:]) + `,"boosts":[0,20,45,75,110],"blades":` + jsonStrList(toolTierBladeColors[:]) +
		`,"recipes":[` + strings.Join(recipes, ",") + `]}`)

	var deepBlocks []string
	for _, b := range deepBlockSpecs {
		deepBlocks = append(deepBlocks, `{"name":`+strconv.Quote(b.Name)+`,"solid":`+jsonBool(b.Solid)+`,"light":`+itoa(b.Light)+`,"placeable":`+jsonBool(b.Placeable)+`,"cost":[`+i64(b.PlaceCost[0])+","+i64(b.PlaceCost[1])+","+i64(b.PlaceCost[2])+","+i64(b.PlaceCost[3])+`]}`)
	}
	sb.WriteString(`,"deep":{"w":` + itoa(DeepW) + `,"h":` + itoa(DeepH) + `,"spawnX":` + itoa(DeepSpawnX) + `,"spawnY":` + itoa(DeepSpawnY) + `,"seed":` + itoa(worldSeed) +
		`,"maxKills":` + itoa(MaxDeepKills) + `,"blocks":[` + strings.Join(deepBlocks, ",") + `],"mobs":` + jsonStrList(mobNames[:]) + `}`)

	// Avatars: option names, colour tables and the assembled bitmap of every
	// hair x hat x tool combination (colours are applied by letter).
	// The story: letter, Ledger pages, ruins and camps, so the client tells the same tale.
	var pageList, ruinList, campList []string
	for _, p := range pages {
		pageList = append(pageList, `{"title":`+jsonStr(p.Title)+`,"place":`+jsonStr(p.Place)+`,"text":`+jsonStr(p.Text)+`,"keeper":`+jsonStr(p.Keeper)+`}`)
	}
	for _, r := range ruinSpecs {
		ruinList = append(ruinList, `{"kind":`+itoa(r.Kind)+`,"x":`+itoa(r.X)+`,"y":`+itoa(r.Y)+`,"need":[`+i64(r.Need[0])+`,`+i64(r.Need[1])+`,`+i64(r.Need[2])+`,`+i64(r.Need[3])+`]}`)
	}
	for _, c := range campSpecs {
		campList = append(campList, `{"x":`+itoa(c.X)+`,"y":`+itoa(c.Y)+`,"half":`+itoa(c.Half)+`}`)
	}
	sb.WriteString(`,"story":{"letter":`+jsonStr(ilseLetter)+`,"lastEntry":`+jsonStr(lastEntry)+`,"pages":[`+strings.Join(pageList, ",")+`],"ruins":[`+strings.Join(ruinList, ",")+`],"camps":[`+strings.Join(campList, ",")+`],"fates":`+jsonStrList(fateText[:])+`,"voteHours":`+i64(int64(VoteWindow.Hours()))+`}`)
	sb.WriteString(`,"avatar":{"options":[`)
	for slot := 0; slot <= 6; slot++ {
		if slot > 0 {
			sb.WriteString(",")
		}
		sb.WriteString(jsonStrList(avatarOptions(slot)))
	}
	sb.WriteString(`],"hex":[`)
	sizes := []int{numSkins, numHairColors, numClothColors, numHats, numHats}
	for table, n := range sizes {
		if table > 0 {
			sb.WriteString(",")
		}
		var list []string
		for i := 0; i < n; i++ {
			list = append(list, avatarHex(table, i))
		}
		sb.WriteString(jsonStrList(list))
	}
	sb.WriteString(`],"rows":{`)
	first = true
	for hair := 0; hair < numHairStyles; hair++ {
		for hat := 0; hat < numHats; hat++ {
			for tool := 0; tool < numTools; tool++ {
				if !first {
					sb.WriteString(",")
				}
				first = false
				sb.WriteString(`"` + itoa(hair) + `-` + itoa(hat) + `-` + itoa(tool) + `":` + jsonStrList(avatarRows(Look{Hair: hair, Hat: hat, Tool: tool})))
			}
		}
	}
	sb.WriteString(`}}`)

	sb.WriteString(`,"rules":{"startBundle":[` + i64(StartBundle[0]) + `,` + i64(StartBundle[1]) + `,` + i64(StartBundle[2]) + `,` + i64(StartBundle[3]) + `],"maxEnergy":` + itoa(MaxEnergy) + `,"gatherReach":` + itoa(GatherReach) + `,"buildReach":` + itoa(BuildReach) + `,"regrowSec":` + i64(int64(RegrowTime.Seconds())) + `,"seasonSec":` + i64(int64(SeasonLength.Seconds())) + `}`)
	// the body: skills, training yard, food values and gear
	var gear, food []string
	for _, g := range gearSpecs {
		gear = append(gear, `{"name":`+jsonStr(g.Name)+`,"slot":`+itoa(g.Slot)+`,"cost":`+jsonInts(g.Cost[0], g.Cost[1], g.Cost[2], g.Cost[3])+`,"iron":`+i64(g.Iron)+`,"armor":`+itoa(g.Armor)+`,"agi":`+itoa(g.Agi)+`,"stamina":`+itoa(g.Stamina)+`}`)
	}
	for _, n := range cropFood {
		food = append(food, "["+i64(n.Kcal)+","+i64(n.Protein)+"]")
	}
	sb.WriteString(`,"body":{"skills":["strength","endurance","agility"],"yard":[` + itoa(YardX) + `,` + itoa(YardY) + `],"yardReach":` + itoa(YardReach) +
		`,"trainStamina":` + itoa(TrainStamina) + `,"trainXP":` + itoa(TrainXP) +
		`,"dailyKcal":` + itoa(DailyKcal) + `,"dailyProtein":` + itoa(DailyProtein) + `,"fullKcal":` + itoa(FullKcal) +
		`,"food":[` + itoa(FoodKcal) + `,` + itoa(FoodProtein) + `],"crops":[` + strings.Join(food, ",") + `],"gear":[` + strings.Join(gear, ",") + `]` +
		`,"maxSpars":` + itoa(MaxSpars) + `,"sparStamina":` + itoa(SparStamina) + `}`)
	var pool []string
	for _, t := range taskPool() {
		pool = append(pool, `{"kind":`+itoa(t.Kind)+`,"goal":`+i64(t.Goal)+`,"gold":`+i64(t.Gold)+`,"rep":`+i64(t.Rep)+`,"text":`+jsonStr(t.Text)+`}`)
	}
	sb.WriteString(`,"tasks":{"pool":[` + strings.Join(pool, ",") + `],"perDay":` + itoa(TasksPerDay) + `,"bonusGold":` + i64(TaskBonusGold) + `,"bonusRep":` + i64(TaskBonusRep) + `}`)
	sb.WriteString(`}`)

	out := sb.String()
	if len(out) < 20000 {
		t.Fatal("export looks too small")
	}
	println("CLIENT|" + out)
}

func cellOrderList() []int {
	buildCellOrder()
	return cellOrder
}

func jsonIntList(l []int) string {
	out := "["
	for i, n := range l {
		if i > 0 {
			out += ","
		}
		out += itoa(n)
	}
	return out + "]"
}
