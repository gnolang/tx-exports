package hearthstead

import (
	"strconv"
	"strings"
	"time"
)

// ---------------------------------------------------------------- inter-realm API

// TownSummary is a read-only snapshot of Hearthstead for other Gno realms.
type TownSummary struct {
	Level          int
	LevelName      string
	Population     int64
	Villagers      int
	Buildings      int
	OpenSites      int
	Season         string
	Weather        string
	Night          bool
	Hungry         bool
	Festival       bool
	GranaryFed     int64
	FoodNeed       int64
	GranaryReserve int64
	Treasury       Bundle
	MarketPool     Bundle
}

// GetTownSummary returns a snapshot of the town state for inter-realm callers.
func GetTownSummary() TownSummary {
	now := time.Now()
	return TownSummary{
		Level:          level,
		LevelName:      levelNames[level],
		Population:     population(),
		Villagers:      len(joinOrder),
		Buildings:      len(buildings),
		OpenSites:      len(sites),
		Season:         seasonNames[seasonAt(now)],
		Weather:        weatherName(weatherFor(now)),
		Night:          isNight(now),
		Hungry:         effectivelyHungry(now),
		Festival:       festivalActive(now),
		GranaryFed:     fedOn(now),
		FoodNeed:       foodNeed(),
		GranaryReserve: granaryReserve,
		Treasury:       treasury,
		MarketPool:     marketPool,
	}
}

// GetBuilding returns a copy of building #id (1-based) for other realms.
func GetBuilding(id int) (Building, bool) {
	if id < 1 || id > len(buildings) {
		return Building{}, false
	}
	b := *buildings[id-1]
	b.Top = append([]address(nil), b.Top...)
	return b, true
}

// GetBuildingAt returns the finished building on tile (x, y), if any.
func GetBuildingAt(x, y int) (Building, bool) {
	b := buildingAt(x, y)
	if b == nil {
		return Building{}, false
	}
	cp := *b
	cp.Top = append([]address(nil), cp.Top...)
	return cp, true
}

// GetSite returns a copy of open construction site #id, if active.
func GetSite(id int) (Site, bool) {
	s, _ := findSite(id)
	if s == nil {
		return Site{}, false
	}
	cp := *s
	cp.Order = append([]address(nil), cp.Order...)
	cp.Rep = nil
	return cp, true
}

// GetTerrain returns the terrain name and rare landmark name (if any) at (x, y).
func GetTerrain(x, y int) (string, string) {
	t := terrainAt(x, y)
	return terrainNames[t], landmarkNames[landmarkOnTile(x, y, t)]
}

// GetLeaderboard returns copies of up to n top villagers by reputation.
func GetLeaderboard(n int) []Villager {
	if n <= 0 {
		return nil
	}
	if n > 50 {
		n = 50
	}
	top := topVillagers(n)
	out := make([]Villager, len(top))
	for i, v := range top {
		out[i] = *v
	}
	return out
}

// GetMerchantPos returns the current season's Wandering Merchant camp tile.
func GetMerchantPos() (int, int) {
	m := merchantOffer(time.Now())
	return m.X, m.Y
}

// GetPlots returns copies of the plots on a villager's island.
func GetPlots(owner address) []Plot {
	is, ok := islands[owner]
	if !ok {
		return nil
	}
	out := make([]Plot, len(is.Plots))
	for i, p := range is.Plots {
		out[i] = *p
	}
	return out
}

// GetChat returns up to n most recent Town Square chat messages.
func GetChat(n int) []ChatMessage {
	if n <= 0 || len(townChat) == 0 {
		return nil
	}
	if n > len(townChat) {
		n = len(townChat)
	}
	out := make([]ChatMessage, n)
	copy(out, townChat[len(townChat)-n:])
	return out
}

// GetTownMotto returns the current Mason/Elder-pinned town motto, if any.
func GetTownMotto() string { return townMotto }

// RenderAvatarSVG returns the standalone animated SVG of a villager's avatar
// so other Gno realms (profiles, boards, DAOs) can embed live Hearthstead art.
func RenderAvatarSVG(name string) string {
	if !validName(name) {
		return ""
	}
	a, ok := byName[lowerStr(name)]
	if !ok {
		return ""
	}
	v := villagers[a]
	return avatarSVGTiered(v.Look, avatarToolTier(v))
}

// RenderBadgeSVG returns an embeddable 260x72 pixel-art citizen badge SVG
// showing a villager's live avatar, name, rank, reputation and town era.
func RenderBadgeSVG(name string) string {
	if !validName(name) {
		return ""
	}
	a, ok := byName[lowerStr(name)]
	if !ok {
		return ""
	}
	v := villagers[a]
	rank := rankOf(v.Rep)
	accent := "#8d99ae"
	switch rank {
	case "Builder":
		accent = "#52b788"
	case "Mason":
		accent = "#4ea8de"
	case "Elder":
		accent = "#f2c14e"
	}
	var sb strings.Builder
	sb.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="260" height="72" viewBox="0 0 260 72">`)
	sb.WriteString(`<rect width="260" height="72" rx="8" fill="#1e222a" stroke="` + accent + `" stroke-width="2"/>`)
	sb.WriteString(`<rect x="8" y="8" width="56" height="56" rx="6" fill="#e9f3e1"/>`)
	sb.WriteString(`<rect x="8" y="56" width="56" height="8" rx="2" fill="#7ec850"/>`)
	sb.WriteString(`<defs>`)
	writeAvatarTiered(&sb, "bdg", v.Look, avatarToolTier(v), false)
	sb.WriteString(`</defs>`)
	sb.WriteString(`<g transform="translate(12 10) scale(3)" shape-rendering="crispEdges"><use href="#bdg"><animateTransform attributeName="transform" type="translate" values="0 0;0 -0.5;0 0" dur="1.6s" repeatCount="indefinite"/></use></g>`)
	sb.WriteString(`<text x="76" y="25" font-family="monospace" font-size="14" font-weight="bold" fill="#ffffff">` + v.Name + `</text>`)
	sb.WriteString(`<text x="76" y="43" font-family="monospace" font-size="11" fill="` + accent + `">` + rank + ` · ` + i64(v.Rep) + ` rep</text>`)
	sb.WriteString(`<text x="76" y="59" font-family="monospace" font-size="10" fill="#9aa5b1">Hearthstead ` + levelNames[level] + ` · (` + coordName(v.X, v.Y) + `)</text>`)
	sb.WriteString(`</svg>`)
	return sb.String()
}

// ---------------------------------------------------------------- nearby helpers

type nearbySpot struct {
	x, y int
	ok   bool
}

type nearbySpots struct {
	forest   nearbySpot
	mountain nearbySpot
	water    nearbySpot
}

// findNearestSpots finds the closest walkable tile adjacent to Forest, Mountain,
// and Water within maxR tiles of (x0, y0) in ONE batch-lattice pass.
func findNearestSpots(x0, y0, maxR int) nearbySpots {
	minX, maxX := clamp(x0-maxR-1, 0, WorldW-1), clamp(x0+maxR+1, 0, WorldW-1)
	minY, maxY := clamp(y0-maxR-1, 0, WorldH-1), clamp(y0+maxR+1, 0, WorldH-1)
	gw, gh := maxX-minX+1, maxY-minY+1

	e1x, e1y := minX>>4, minY>>4
	e1w, e1h := (maxX>>4)-e1x+2, (maxY>>4)-e1y+2
	latE1 := buildLattice(e1x, e1y, e1w, e1h, worldSeed)

	e2x, e2y := minX>>3, minY>>3
	e2w, e2h := (maxX>>3)-e2x+2, (maxY>>3)-e2y+2
	latE2 := buildLattice(e2x, e2y, e2w, e2h, worldSeed+1)
	latM := buildLattice(e2x, e2y, e2w, e2h, worldSeed+3)

	rx, ry := minX>>5, minY>>5
	rw, rh := (maxX>>5)-rx+2, (maxY>>5)-ry+2
	latR := buildLattice(rx, ry, rw, rh, worldSeed+2)

	grid := make([]int, gw*gh)
	for gy := 0; gy < gh; gy++ {
		wy := minY + gy
		row := gy * gw
		for gx := 0; gx < gw; gx++ {
			wx := minX + gx
			e1 := sampleLattice(latE1, e1w, e1x, e1y, wx, wy, 4)
			e2 := sampleLattice(latE2, e2w, e2x, e2y, wx, wy, 3)
			elev := classifyElev(wx, wy, (2*e1+e2)/3)
			switch {
			case elev < 330:
				grid[row+gx] = TWater
			case elev > 700:
				grid[row+gx] = TMountain
			default:
				rv := sampleLattice(latR, rw, rx, ry, wx, wy, 5)
				if rv > 496 && rv < 528 {
					grid[row+gx] = TWater
				} else if elev < 370 {
					grid[row+gx] = TSand
				} else {
					m := sampleLattice(latM, e2w, e2x, e2y, wx, wy, 3)
					if abs(wx-WorldW/2) < 6 && abs(wy-WorldH/2) < 6 {
						m -= 220
					}
					if m > 585 {
						grid[row+gx] = TForest
					} else {
						grid[row+gx] = TGrass
					}
				}
			}
		}
	}

	at := func(wx, wy int) int {
		if wx < minX || wx > maxX || wy < minY || wy > maxY {
			return TWater
		}
		return grid[(wy-minY)*gw+(wx-minX)]
	}
	var out nearbySpots
	for r := 0; r <= maxR && !(out.forest.ok && out.mountain.ok && out.water.ok); r++ {
		for dy := -r; dy <= r; dy++ {
			for dx := -r; dx <= r; dx++ {
				if abs(dx) != r && abs(dy) != r {
					continue
				}
				x, y := x0+dx, y0+dy
				if !inWorld(x, y) || !walkable(at(x, y)) {
					continue
				}
				var mask uint32
				for ny := -1; ny <= 1; ny++ {
					for nx := -1; nx <= 1; nx++ {
						mask |= 1 << uint(at(x+nx, y+ny))
					}
				}
				if !out.forest.ok && mask&(1<<uint(TForest)) != 0 {
					out.forest = nearbySpot{x, y, true}
				}
				if !out.mountain.ok && mask&(1<<uint(TMountain)) != 0 {
					out.mountain = nearbySpot{x, y, true}
				}
				if !out.water.ok && mask&(1<<uint(TWater)) != 0 {
					out.water = nearbySpot{x, y, true}
				}
			}
		}
	}
	return out
}

// nearestBuildingOf finds the closest finished building of kind k.
func nearestBuildingOf(x0, y0, k int) (*Building, bool) {
	if built[k] == 0 {
		return nil, false
	}
	var best *Building
	bestD := 1 << 30
	for _, b := range buildings {
		if b.Kind != k {
			continue
		}
		d := dist(x0, y0, b.X, b.Y)
		if d < bestD {
			best = b
			bestD = d
		}
	}
	return best, best != nil
}

// ---------------------------------------------------------------- machine-readable JSON API (AI / gnomcp)

func jsonBool(b bool) string {
	if b {
		return "true"
	}
	return "false"
}

func jsonBundle(b Bundle) string {
	return `{"wood":` + i64(b[Wood]) + `,"stone":` + i64(b[Stone]) + `,"food":` + i64(b[Food]) + `,"gold":` + i64(b[Gold]) + `}`
}

func renderAPI(parts []string, now time.Time) string {
	if len(parts) >= 2 && parts[1] == "world" {
		return renderAPIWorld(now)
	}
	if len(parts) == 3 && parts[1] == "v" {
		return renderAPIVillager(parts[2], now)
	}
	if len(parts) == 4 && parts[1] == "tile" {
		x, y := atoiOr(parts[2], -1), atoiOr(parts[3], -1)
		return renderAPITile(x, y)
	}
	if len(parts) == 2 && parts[1] == "live" {
		return renderAPILive("", now)
	}
	if len(parts) == 3 && parts[1] == "live" {
		return renderAPILive(parts[2], now)
	}
	return `{"endpoints":["api/world","api/v/<name>","api/tile/<x>/<y>","api/live","api/live/<name>"]}`
}

func renderAPIWorld(now time.Time) string {
	m := merchantOffer(now)
	var sb strings.Builder
	sb.WriteString(`{"level":` + itoa(level) + `,"levelName":"` + levelNames[level] + `"`)
	sb.WriteString(`,"population":` + i64(population()) + `,"villagers":` + strconv.Itoa(len(joinOrder)))
	sb.WriteString(`,"buildings":` + strconv.Itoa(len(buildings)) + `,"manors":` + strconv.Itoa(manors) + `,"openSites":` + strconv.Itoa(len(sites)) + `,"plots":` + strconv.Itoa(growingCrops()))
	sb.WriteString(`,"token":{"symbol":"HEARTH","supply":` + i64(TotalSupply()) + `,"vaultUgnot":` + i64(ugnotIn) + `}`)
	sb.WriteString(`,"motto":"` + townMotto + `"`)
	sb.WriteString(`,"season":"` + seasonNames[seasonAt(now)] + `","weather":"` + weatherName(weatherFor(now)) + `"`)
	sb.WriteString(`,"night":` + jsonBool(isNight(now)) + `,"hungry":` + jsonBool(effectivelyHungry(now)))
	sb.WriteString(`,"festival":` + jsonBool(festivalActive(now)))
	sb.WriteString(`,"granary":{"fed":` + i64(fedOn(now)) + `,"need":` + i64(foodNeed()) + `,"reserve":` + i64(granaryReserve) + `,"reserveCap":` + i64(reserveCap()) + `}`)
	sb.WriteString(`,"treasury":` + jsonBundle(treasury))
	sb.WriteString(`,"market":{"open":` + jsonBool(hasBuilt(Market)) + `,"pool":` + jsonBundle(marketPool) + `,"swaps":` + i64(marketSwaps) + `}`)
	sb.WriteString(`,"merchant":{"x":` + itoa(m.X) + `,"y":` + itoa(m.Y) + `,"wants":"` + resNames[m.Res] + `","qty":` + i64(m.Qty) + `,"gold":` + i64(m.Gold) + `}`)
	sb.WriteString(`,"sites":[`)
	lim := minInt(len(sites), 12)
	for i := 0; i < lim; i++ {
		s := sites[len(sites)-1-i]
		if i > 0 {
			sb.WriteByte(',')
		}
		sb.WriteString(`{"id":` + strconv.Itoa(s.ID) + `,"kind":"` + kinds[s.Kind].Name + `","x":` + itoa(s.X) + `,"y":` + itoa(s.Y) + `,"need":` + jsonBundle(s.Need) + `,"paid":` + jsonBundle(s.Paid) + `}`)
	}
	sb.WriteString(`],"leaders":[`)
	top := topVillagers(10)
	for i, v := range top {
		if i > 0 {
			sb.WriteByte(',')
		}
		sb.WriteString(`{"name":"` + v.Name + `","rank":"` + rankOf(v.Rep) + `","rep":` + i64(v.Rep) + `}`)
	}
	sb.WriteString(`],"chat":[`)
	cLim := minInt(len(townChat), 8)
	for i := 0; i < cLim; i++ {
		cm := townChat[len(townChat)-1-i]
		if i > 0 {
			sb.WriteByte(',')
		}
		sb.WriteString(`{"name":"` + cm.Name + `","text":"` + cm.Text + `"}`)
	}
	sb.WriteString(`]}`)
	return sb.String()
}

func renderAPIVillager(name string, now time.Time) string {
	if !validName(name) {
		return `{"error":"invalid name"}`
	}
	a, ok := byName[lowerStr(name)]
	if !ok {
		return `{"error":"villager not found"}`
	}
	v := villagers[a]
	t := terrainAt(v.X, v.Y)
	lm := landmarkOnTile(v.X, v.Y, t)
	state := "idle"
	jobName := ""
	switch {
	case v.walking(now):
		state = "walking"
	case v.Job != noJob && now.Before(v.JobEnd):
		state = "working"
		jobName = jobs[v.Job].Name
	case v.Job != noJob:
		state = "ready_to_collect"
		jobName = jobs[v.Job].Name
	}
	var sb strings.Builder
	sb.WriteString(`{"name":"` + v.Name + `","rank":"` + rankOf(v.Rep) + `","rep":` + i64(v.Rep))
	sb.WriteString(`,"x":` + itoa(v.X) + `,"y":` + itoa(v.Y) + `,"terrain":"` + terrainNames[t] + `","landmark":"` + landmarkNames[lm] + `"`)
	sb.WriteString(`,"state":"` + state + `","job":"` + jobName + `","energyLeft":` + itoa(v.energyLeft(now)) + `,"maxEnergy":` + itoa(v.maxEnergy()) + `,"maxPlots":` + itoa(v.maxPlots()))
	sb.WriteString(`,"res":` + jsonBundle(v.Res) + `,"iron":` + i64(v.Iron))
	sb.WriteString(`,"parts":{"planks":` + i64(v.Parts[PartPlanks]) + `,"bricks":` + i64(v.Parts[PartBricks]) + `,"nails":` + i64(v.Parts[PartNails]) + `}`)
	sb.WriteString(`,"tools":{"axe":` + itoa(v.Tools[ToolAxe]) + `,"pickaxe":` + itoa(v.Tools[ToolPickaxe]) + `,"hoe":` + itoa(v.Tools[ToolHoe]) + `,"rod":` + itoa(v.Tools[ToolRod]) + `}`)
	sb.WriteString(`,"given":` + jsonBundle(v.Given))
	sb.WriteString(`,"nearby":{`)
	first := true
	addPos := func(k string, x, y int, ok bool) {
		if !ok {
			return
		}
		if !first {
			sb.WriteByte(',')
		}
		first = false
		sb.WriteString(`"` + k + `":{"x":` + itoa(x) + `,"y":` + itoa(y) + `,"dist":` + itoa(dist(v.X, v.Y, x, y)) + `}`)
	}
	spots := findNearestSpots(v.X, v.Y, 12)
	addPos("forest", spots.forest.x, spots.forest.y, spots.forest.ok)
	addPos("mountain", spots.mountain.x, spots.mountain.y, spots.mountain.ok)
	addPos("water", spots.water.x, spots.water.y, spots.water.ok)
	if b, bok := nearestBuildingOf(v.X, v.Y, Tavern); bok {
		addPos("tavern", b.X, b.Y, true)
	}
	if b, bok := nearestBuildingOf(v.X, v.Y, Market); bok {
		addPos("market", b.X, b.Y, true)
	}
	m := merchantOffer(now)
	addPos("merchant", m.X, m.Y, true)
	sb.WriteString(`}}`)
	return sb.String()
}

func renderAPITile(x, y int) string {
	if !inWorld(x, y) {
		return `{"error":"outside world"}`
	}
	t := terrainAt(x, y)
	lm := landmarkOnTile(x, y, t)
	var sb strings.Builder
	sb.WriteString(`{"x":` + itoa(x) + `,"y":` + itoa(y) + `,"terrain":"` + terrainNames[t] + `","landmark":"` + landmarkNames[lm] + `"`)
	sb.WriteString(`,"walkable":` + jsonBool(walkable(t)) + `,"buildable":` + jsonBool(buildableTerrain(t)))
	if b := buildingAt(x, y); b != nil {
		sb.WriteString(`,"building":{"id":` + strconv.Itoa(b.ID) + `,"kind":"` + kinds[b.Kind].Name + `"}`)
	}
	if sid, ok := siteAt[key(x, y)]; ok {
		if s, _ := findSite(sid); s != nil {
			sb.WriteString(`,"site":{"id":` + strconv.Itoa(s.ID) + `,"kind":"` + kinds[s.Kind].Name + `"}`)
		}
	}
	sb.WriteString(`,"boosts":{"wood":` + i64(boostPct(Woodcutting, x, y)) + `,"stone":` + i64(boostPct(Quarrying, x, y)) + `,"food":` + i64(boostPct(Farming, x, y)) + `,"fish":` + i64(boostPct(Fishing, x, y)) + `,"gold":` + i64(boostPct(Trading, x, y)) + `}}`)
	return sb.String()
}
