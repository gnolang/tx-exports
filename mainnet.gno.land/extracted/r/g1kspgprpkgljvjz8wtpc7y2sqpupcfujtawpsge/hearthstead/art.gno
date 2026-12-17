package hearthstead

import (
	"crypto/sha256"
	"encoding/base64"
	"strconv"
	"strings"
	"time"
)

// The map is a camera on the world: ViewW x ViewH tiles around a centre.
const (
	ViewW            = 16
	ViewH            = 10
	tilePx           = 16
	labelW           = 12
	skyH             = 24
	mapX             = labelW
	mapY             = skyH + 8
	viewPW           = mapX + ViewW*tilePx + 2
	viewPH           = mapY + ViewH*tilePx + 2
	scaleX           = 3
	maxAvatarsInView = 40
)

// Weather of a day: clear, rain or snow.
const (
	Clear = iota
	Rain
	Snow
)

func weatherFor(t time.Time) int {
	h := sha256.Sum256([]byte("hearthstead/weather/" + strconv.FormatInt(dayOf(t), 10)))
	roll := int(h[0]) % 100
	if seasonAt(t) == Winter {
		if roll < 45 {
			return Snow
		}
		return Clear
	}
	if roll < 25 {
		return Rain
	}
	return Clear
}

func weatherName(w int) string {
	switch w {
	case Rain:
		return "rainy"
	case Snow:
		return "snowy"
	default:
		return "clear"
	}
}

func itoa(n int) string { return strconv.Itoa(n) }

func cropRipeName(c int) string {
	switch c {
	case CropTurnip:
		return "turnip"
	case CropWheat:
		return "wheat"
	case CropPumpkin:
		return "pumpkin"
	case CropSunberry:
		return "sunberry"
	}
	return "turnip"
}

// writeSprite defines a sprite as one <path> per colour, inside <g id=...>.
func writeSprite(sb *strings.Builder, id string, rows []string, pal map[byte]string, swap map[byte]string) {
	dig := [17]string{"0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "10", "11", "12", "13", "14", "15", "16"}
	var slot [128]int
	var builders []*strings.Builder
	var order []byte
	for y, row := range rows {
		ys := dig[y]
		for x := 0; x < len(row); {
			ch := row[x]
			if ch == '.' {
				x++
				continue
			}
			end := x + 1
			for end < len(row) && row[end] == ch {
				end++
			}
			idx := slot[ch]
			if idx == 0 {
				builders = append(builders, &strings.Builder{})
				idx = len(builders)
				slot[ch] = idx
				order = append(order, ch)
			}
			p := builders[idx-1]
			w := dig[end-x]
			p.WriteByte('M')
			p.WriteString(dig[x])
			p.WriteByte(' ')
			p.WriteString(ys)
			p.WriteByte('h')
			p.WriteString(w)
			p.WriteString("v1h-")
			p.WriteString(w)
			p.WriteByte('z')
			x = end
		}
	}
	sb.WriteString(`<g id="` + id + `">`)
	for i, ch := range order {
		col := pal[ch]
		if swap != nil {
			if c, ok := swap[ch]; ok {
				col = c
			}
		}
		if col == "" {
			continue
		}
		sb.WriteString(`<path fill="` + col + `" d="` + builders[i].String() + `"/>`)
	}
	sb.WriteString(`</g>`)
}

// writeAvatar writes a villager sprite directly from pre-baked layer paths in O(1),
// tinting the equipped tool blade by its real crafted tier (0..4).
func writeAvatar(sb *strings.Builder, id string, l Look, night bool) {
	writeAvatarTiered(sb, id, l, 0, night)
}

func writeAvatarTiered(sb *strings.Builder, id string, l Look, toolTier int, night bool) {
	skin := shadeIf(avatarHex(0, l.Skin), night)
	dark := shadeIf("#2b2b2b", night)
	shirt := shadeIf(avatarHex(2, l.Shirt), night)
	pants := shadeIf(avatarHex(2, l.Pants), night)
	glove := skin
	switch l.Gloves {
	case 1:
		glove = shadeIf("#7a5230", night)
	case 2:
		glove = shadeIf("#f2c14e", night)
	}
	sb.WriteString(`<g id="` + id + `">`)
	sb.WriteString(`<path fill="` + skin + `" d="` + bodySkinPath + `"/>`)
	sb.WriteString(`<path fill="` + dark + `" d="` + bodyDarkPath + `"/>`)
	sb.WriteString(`<path fill="` + shirt + `" d="` + bodyShirtPath + `"/>`)
	sb.WriteString(`<path fill="` + glove + `" d="` + bodyGlovePath + `"/>`)
	sb.WriteString(`<path fill="` + pants + `" d="` + bodyPantsPath + `"/>`)
	hairP := [numHairStyles]string{
		"M6 2h4v1h-4zM5 3h1v1h-1zM10 3h1v1h-1z",
		"M6 2h4v1h-4zM5 3h1v4h-1zM10 3h1v4h-1z",
		"",
		"M6 1h1v1h-1zM8 1h1v1h-1zM10 1h1v1h-1zM5 2h6v1h-6z",
		"M7 1h2v1h-2zM6 2h4v1h-4zM5 3h1v1h-1zM10 3h1v1h-1z",
	}
	if hp := hairP[l.Hair]; hp != "" {
		sb.WriteString(`<path fill="` + shadeIf(avatarHex(1, l.HairColor), night) + `" d="` + hp + `"/>`)
	}
	if l.Hat > 0 {
		hatP := [numHats][2]string{
			{"", ""},
			{"M7 0h2v1h-2zM6 1h4v1h-4zM4 2h1v1h-1zM11 2h1v1h-1z", "M5 2h6v1h-6z"},
			{"M6 1h4v2h-4z", "M10 2h2v1h-2z"},
			{"M5 1h6v1h-6zM5 2h1v4h-1zM10 2h1v4h-1z", "M6 2h4v1h-4z"},
			{"M7 0h1v1h-1zM6 1h4v1h-4zM4 2h8v1h-8z", "M8 0h1v1h-1z"},
			{"M7 2h1v1h-1zM9 2h1v1h-1z", "M6 2h1v1h-1zM8 2h1v1h-1zM10 2h1v1h-1z"},
			{"", "M6 1h1v1h-1zM8 1h1v1h-1zM10 1h1v1h-1zM6 2h5v1h-5z"},
		}
		if h0 := hatP[l.Hat][0]; h0 != "" {
			sb.WriteString(`<path fill="` + shadeIf(avatarHex(3, l.Hat), night) + `" d="` + h0 + `"/>`)
		}
		if h1 := hatP[l.Hat][1]; h1 != "" {
			sb.WriteString(`<path fill="` + shadeIf(avatarHex(4, l.Hat), night) + `" d="` + h1 + `"/>`)
		}
	}
	if l.Tool > 0 {
		toolP := [numTools][3]string{
			{"", "", ""},
			{"M11 6h2v1h-2zM11 7h1v1h-1z", "M12 7h1v3h-1z", ""},
			{"M10 6h3v1h-3z", "M11 7h1v3h-1z", ""},
			{"", "M12 3h1v2h-1zM11 5h1v3h-1z", "M14 5h1v2h-1z"},
			{"M10 6h2v1h-2z", "M11 7h1v3h-1z", ""},
		}
		tp := toolP[l.Tool]
		bladeCol := toolTierBladeColors[clamp(toolTier, 0, 4)]
		if tp[0] != "" {
			sb.WriteString(`<path fill="` + shadeIf(bladeCol, night) + `" d="` + tp[0] + `"/>`)
		}
		if tp[1] != "" {
			sb.WriteString(`<path fill="` + shadeIf("#8a5a2b", night) + `" d="` + tp[1] + `"/>`)
		}
		if tp[2] != "" {
			sb.WriteString(`<path fill="` + shadeIf("#ffffff", night) + `" d="` + tp[2] + `"/>`)
		}
	}
	sb.WriteString(`</g>`)
}

func use(sb *strings.Builder, id string, x, y int) {
	sb.WriteString(`<use href="#` + id + `" x="` + itoa(x) + `" y="` + itoa(y) + `"/>`)
}

func shadeIf(hex string, night bool) string {
	if night {
		return shade(hex)
	}
	return hex
}

// viewOrigin is the world tile at the top-left of a view centred on (cx, cy).
func viewOrigin(cx, cy int) (int, int) { return cx - ViewW/2, cy - ViewH/2 }

// mapSVG draws the view centred on (cx, cy) at a moment.
func mapSVG(now time.Time, cx, cy int) string {
	return mapSVGFocusTile(now, cx, cy, "", -1, -1)
}

func mapSVGFocus(now time.Time, cx, cy int, focusAddr address) string {
	return mapSVGFocusTile(now, cx, cy, focusAddr, -1, -1)
}

func villagerPos(v *Villager, now time.Time) (int, int, bool) {
	if !v.walking(now) {
		return v.X, v.Y, false
	}
	left := v.ArriveAt.Sub(now)
	trip := time.Duration(dist(v.FromX, v.FromY, v.X, v.Y)) * TravelPerTile
	if trip <= 0 {
		return v.X, v.Y, true
	}
	f := int64(trip-left) * 100 / int64(trip)
	wx := v.FromX + int(int64(v.X-v.FromX)*f/100)
	wy := v.FromY + int(int64(v.Y-v.FromY)*f/100)
	return wx, wy, true
}

// mapSVGFocusTile draws the view centred on (cx, cy) with pure SMIL pixel-art
// animations: flowing water, stepped pixel smoke, waving banners, launching
// fireworks, swaying crops, working/walking villagers, and speech bubbles.
func mapSVGFocusTile(now time.Time, cx, cy int, focusAddr address, focusX, focusY int) string {
	season := seasonAt(now)
	night := isNight(now)
	weather := weatherFor(now)
	fest := festivalActive(now)
	pal := paletteFor(level, season, night)
	grass := [numSeasons][2]string{
		Spring: {"#86cf5a", "#6fb848"},
		Summer: {"#6fbf45", "#5aa536"},
		Autumn: {"#c4a24a", "#a98a3a"},
		Winter: {"#e8f0f4", "#cfdbe2"},
	}[season]
	if night {
		grass = [2]string{shade(grass[0]), shade(grass[1])}
	}
	road := [5][2]string{
		{"#c29f6d", "#9e7c4f"},
		{"#c29f6d", "#9e7c4f"},
		{"#a4acb4", "#7e8790"},
		{"#b2bac2", "#87919c"},
		{"#dfe4e8", "#c9b37e"},
	}[level]
	if night {
		road = [2]string{shade(road[0]), shade(road[1])}
	}
	ox, oy := viewOrigin(cx, cy)
	px := func(wx int) int { return mapX + (wx-ox)*tilePx }
	py := func(wy int) int { return mapY + (wy-oy)*tilePx }
	inView := func(wx, wy int) bool { return wx >= ox && wy >= oy && wx < ox+ViewW && wy < oy+ViewH }

	// Terrain of the view, computed via batch lattice sampling.
	var terr [ViewH][ViewW]int
	usedT := [numTerrain]bool{}
	fillViewTerrain(ox, oy, &terr, &usedT)

	// Spatial chunk bounds overlapping the viewport (at most 2x2 = 4 chunks).
	cx0, cx1 := clamp(ox>>chunkShift, 0, chunkCols-1), clamp((ox+ViewW-1)>>chunkShift, 0, chunkCols-1)
	cy0, cy1 := clamp(oy>>chunkShift, 0, chunkCols-1), clamp((oy+ViewH-1)>>chunkShift, 0, chunkCols-1)

	// Buildings in view via spatial chunks.
	var bs []*Building
	usedK := [numKinds]bool{}
	usedManor := false
	for ccy := cy0; ccy <= cy1; ccy++ {
		base := ccy * chunkCols
		for ccx := cx0; ccx <= cx1; ccx++ {
			for _, b := range chunkBuildings[base+ccx] {
				if inView(b.X, b.Y) {
					bs = append(bs, b)
					if b.Kind == House && b.Tier >= 1 {
						usedManor = true
					} else {
						usedK[b.Kind] = true
					}
				}
			}
		}
	}
	usedStump, usedSapling := false, false
	if len(stumps) > 0 && usedT[TForest] {
		for r := 0; r < ViewH; r++ {
			for c := 0; c < ViewW; c++ {
				if terr[r][c] == TForest {
					switch treeStage(ox+c, oy+r, now) {
					case 0:
						usedStump = true
					case 1:
						usedSapling = true
					}
				}
			}
		}
	}
	var ss []*Site
	for _, s := range sites {
		if inView(s.X, s.Y) {
			ss = append(ss, s)
		}
	}

	// Crops grow on islands, not in the valley, so the valley map shows none.
	var ps []*Plot
	usedSoil, usedWetSoil, usedSprout, usedGrow := false, false, false, false
	var usedRipe [numCrops]bool

	merch := merchantOffer(now)
	showMerchant := inView(merch.X, merch.Y)

	// Auto-roads: check viewport AND 1-tile perimeter so roads never clip at screen edges.
	var hasStruct [ViewH + 2][ViewW + 2]bool
	hasAnyStruct := len(bs) > 0 || len(ss) > 0
	if hasAnyStruct {
		for _, b := range bs {
			if b.Kind != Bridge {
				hasStruct[b.Y-oy+1][b.X-ox+1] = true
			}
		}
		for _, s := range ss {
			if s.Kind != Bridge {
				hasStruct[s.Y-oy+1][s.X-ox+1] = true
			}
		}
		// Check 1-tile border outside the viewport so edge roads connect seamlessly.
		markBorder := func(wx, wy, ri, ci int) {
			if !inWorld(wx, wy) {
				return
			}
			if b := buildingAt(wx, wy); b != nil && b.Kind != Bridge {
				hasStruct[ri][ci] = true
			} else if _, ok := siteAt[key(wx, wy)]; ok {
				hasStruct[ri][ci] = true
			}
		}
		for c := 0; c < ViewW; c++ {
			markBorder(ox+c, oy-1, 0, c+1)
			markBorder(ox+c, oy+ViewH, ViewH+1, c+1)
		}
		for r := 0; r < ViewH; r++ {
			markBorder(ox-1, oy+r, r+1, 0)
			markBorder(ox+ViewW, oy+r, r+1, ViewW+1)
		}
	}

	type spot struct {
		v      *Villager
		x, y   int // pixel position
		moving bool
		focus  bool
		defID  string
	}
	var folk []spot
	seenFolk := map[address]bool{}
	tryAddVillager := func(v *Villager, focus bool) {
		if v == nil || seenFolk[v.Addr] || len(folk) >= maxAvatarsInView {
			return
		}
		wx, wy, moving := villagerPos(v, now)
		if inView(wx, wy) {
			seenFolk[v.Addr] = true
			folk = append(folk, spot{v: v, x: px(wx), y: py(wy) - 3, moving: moving, focus: focus})
		}
	}
	if focusAddr != "" {
		tryAddVillager(villagers[focusAddr], true)
	}
	for _, a := range walkers {
		if len(folk) >= maxAvatarsInView {
			break
		}
		if v, ok := villagers[a]; ok && v.walking(now) {
			tryAddVillager(v, false)
		}
	}
	for ccy := cy0; ccy <= cy1 && len(folk) < maxAvatarsInView; ccy++ {
		base := ccy * chunkCols
		for ccx := cx0; ccx <= cx1 && len(folk) < maxAvatarsInView; ccx++ {
			for _, a := range chunkVillagers[base+ccx] {
				if len(folk) >= maxAvatarsInView {
					break
				}
				tryAddVillager(villagers[a], false)
			}
		}
	}

	var sb strings.Builder
	sb.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="` + itoa(viewPW*scaleX) + `" height="` + itoa(viewPH*scaleX) + `" viewBox="0 0 ` + itoa(viewPW) + ` ` + itoa(viewPH) + `" shape-rendering="crispEdges">`)

	// ---- definitions
	sb.WriteString(`<defs>`)
	sb.WriteString(`<pattern id="grass" width="16" height="16" patternUnits="userSpaceOnUse"><rect width="16" height="16" fill="` + grass[0] + `"/><path fill="` + grass[1] + `" d="M2 3h1v2h-1zM3 4h1v1h-1zM10 9h1v2h-1zM11 10h1v1h-1zM6 13h1v2h-1zM13 2h1v1h-1zM5 7h1v1h-1z"/></pattern>`)
	// Continuously flowing animated water pattern!
	sb.WriteString(`<pattern id="water" width="16" height="16" patternUnits="userSpaceOnUse"><rect width="16" height="16" fill="` + pal['W'] + `"/><path fill="` + pal['w'] + `" d="M1 3h5v1h-5zM9 7h6v1h-6zM3 11h5v1h-5zM11 14h4v1h-4z"/><animateTransform attributeName="patternTransform" type="translate" from="0 0" to="16 0" dur="3.6s" repeatCount="indefinite"/></pattern>`)
	sb.WriteString(`<pattern id="sand" width="16" height="16" patternUnits="userSpaceOnUse"><rect width="16" height="16" fill="` + shadeIf("#e8d59a", night) + `"/><path fill="` + shadeIf("#cdb877", night) + `" d="M3 3h1v1h-1zM11 6h1v1h-1zM6 11h1v1h-1zM13 13h1v1h-1z"/></pattern>`)
	if hasAnyStruct {
		sb.WriteString(`<pattern id="road" width="16" height="16" patternUnits="userSpaceOnUse"><rect width="16" height="16" fill="` + road[0] + `"/><path fill="` + road[1] + `" d="M0 0h16v1h-16zM0 8h16v1h-16zM7 0h1v8h-1zM15 0h1v8h-1zM3 8h1v8h-1zM11 8h1v8h-1z"/></pattern>`)
	}
	if usedT[TForest] {
		writeSprite(&sb, "tree", spriteRows("tree"), pal, nil)
	}
	if usedStump {
		writeSprite(&sb, "stump", spriteRows("stump"), pal, nil)
	}
	if usedSapling {
		writeSprite(&sb, "sapling", spriteRows("sapling"), pal, nil)
	}
	if usedManor {
		writeSprite(&sb, "manor", spriteRows("manor"), pal, nil)
	}
	if usedT[TMountain] {
		writeSprite(&sb, "mountain", spriteRows("mountain"), pal, nil)
	}
	if usedT[TFlowers] {
		writeSprite(&sb, "flowers", spriteRows("flowers"), pal, nil)
	}
	if usedSoil {
		writeSprite(&sb, "soil", spriteRows("soil"), pal, nil)
	}
	if usedWetSoil {
		writeSprite(&sb, "soil_wet", spriteRows("soil_wet"), pal, nil)
	}
	if usedSprout {
		writeSprite(&sb, "sprout", spriteRows("sprout"), pal, nil)
	}
	if usedGrow {
		writeSprite(&sb, "growing", spriteRows("growing"), pal, nil)
	}
	for c := 0; c < numCrops; c++ {
		if usedRipe[c] {
			cn := cropRipeName(c)
			writeSprite(&sb, cn, spriteRows(cn), pal, nil)
		}
	}
	if len(ss) > 0 {
		writeSprite(&sb, "scaffold", spriteRows("scaffold"), pal, nil)
	}
	if showMerchant {
		writeSprite(&sb, "merchant", spriteRows("merchant"), pal, nil)
	}
	for k := 0; k < numKinds; k++ {
		if usedK[k] {
			kn := kindSpriteName(k)
			writeSprite(&sb, kn, spriteRows(kn), pal, nil)
		}
	}
	if usedK[Windmill] {
		writeSprite(&sb, "sails", spriteRows("sails"), pal, nil)
	}
	// Deduplicate identical avatar looks (including real tool tier!) inside <defs>.
	lookDefs := map[int]string{}
	nextAv := 0
	for i := range folk {
		tt := avatarToolTier(folk[i].v)
		lk := lookKey(folk[i].v.Look)*8 + tt
		id, ok := lookDefs[lk]
		if !ok {
			id = "av" + itoa(nextAv)
			nextAv++
			lookDefs[lk] = id
			writeAvatarTiered(&sb, id, folk[i].v.Look, tt, night)
		}
		folk[i].defID = id
	}
	if night {
		writeSprite(&sb, "moon", spriteRows("moon"), baseColorMap(), nil)
	} else if weather == Clear {
		writeSprite(&sb, "sun", spriteRows("sun"), baseColorMap(), nil)
	}
	cloud := "cloud"
	writeSprite(&sb, "cloud", spriteRows("cloud"), pal, nil)
	if weather != Clear {
		cloud = "greycloud"
		writeSprite(&sb, cloud, spriteRows("cloud"), pal, map[byte]string{'e': shadeIf("#cfd6dd", night), 'q': shadeIf("#9aa5af", night)})
	}
	sb.WriteString(`</defs>`)

	// ---- frame and 3-band pixel sky gradient
	sb.WriteString(`<rect width="` + itoa(viewPW) + `" height="` + itoa(viewPH) + `" fill="#24201c"/>`)
	skyBands := [numSeasons][3]string{
		Spring: {"#89cff0", "#b3e5fc", "#dcf4ff"},
		Summer: {"#4ea8e8", "#7ec4f6", "#bae2ff"},
		Autumn: {"#d48357", "#edaa74", "#f8d49a"},
		Winter: {"#9ab2c7", "#bdd0e0", "#dce7f0"},
	}[season]
	if weather != Clear {
		skyBands = [3]string{"#7d8d9b", "#96a6b4", "#b2c0cc"}
	}
	if night {
		skyBands = [3]string{"#081129", "#0f1e42", "#1a2f5c"}
	}
	sb.WriteString(`<rect width="` + itoa(viewPW) + `" height="8" fill="` + skyBands[0] + `"/>`)
	sb.WriteString(`<rect y="8" width="` + itoa(viewPW) + `" height="8" fill="` + skyBands[1] + `"/>`)
	sb.WriteString(`<rect y="16" width="` + itoa(viewPW) + `" height="8" fill="` + skyBands[2] + `"/>`)

	if night {
		for i := 0; i < 16; i++ {
			sx, sy := 6+(i*19)%(viewPW-26), 2+(i*5)%17
			col := "#ffffff"
			if i%4 == 0 {
				col = "#cfe6ff"
			}
			sb.WriteString(`<rect x="` + itoa(sx) + `" y="` + itoa(sy) + `" width="1" height="1" fill="` + col + `"><animate attributeName="opacity" values="1;.15;1" dur="` + itoa(2+i%3) + `.2s" begin="-` + itoa(i%5) + `00ms" repeatCount="indefinite"/></rect>`)
		}
		sb.WriteString(`<rect x="` + itoa(viewPW-20) + `" y="4" width="12" height="12" fill="#d8e8ff" opacity=".12"/>`)
		use(&sb, "moon", viewPW-22, 2)
	} else if weather == Clear {
		sb.WriteString(`<g transform="translate(` + itoa(viewPW-14) + ` 10)"><g><animateTransform attributeName="transform" type="rotate" from="0" to="360" dur="48s" repeatCount="indefinite"/><use href="#sun" x="-8" y="-8"/></g></g>`)
	}
	clouds := 3
	if weather != Clear {
		clouds = 6
	}
	for i := 0; i < clouds; i++ {
		sb.WriteString(`<use href="#` + cloud + `" x="0" y="` + itoa(1+(i%3)*5) + `" opacity=".92"><animateTransform attributeName="transform" type="translate" from="-20 0" to="` + itoa(viewPW) + ` 0" dur="` + itoa(65+i*22) + `s" begin="-` + itoa(i*28) + `s" repeatCount="indefinite"/></use>`)
	}
	// Clear daytime 2-frame flapping pixel birds gliding across the sky.
	if !night && weather == Clear {
		for i := 0; i < 3; i++ {
			by := 5 + i*5
			durS := itoa(22+i*8) + "s"
			begS := "-" + itoa(i*7) + "s"
			sb.WriteString(`<g><animateTransform attributeName="transform" type="translate" from="-8 ` + itoa(by) + `" to="` + itoa(viewPW+8) + ` ` + itoa(by-2+i*2) + `" dur="` + durS + `" begin="` + begS + `" repeatCount="indefinite"/>`)
			sb.WriteString(`<path d="M0 0h1v1h1v1h1v-1h1v-1h1v1h-1v1h-2v-1h-1v-1z" fill="#2c3e50" opacity=".8"><animate attributeName="opacity" values=".8;0;.8" calcMode="discrete" dur=".5s" repeatCount="indefinite"/></path>`)
			sb.WriteString(`<path d="M0 2h1v-1h3v1h1v-1h-5z" fill="#2c3e50" opacity="0"><animate attributeName="opacity" values="0;.8;0" calcMode="discrete" dur=".5s" repeatCount="indefinite"/></path></g>`)
		}
	}
	// Active Town Festival: launching pixel rockets -> expanding multi-colour starbursts + warm skyline lanterns.
	if fest {
		fwCols := [4]string{"#ffeb3b", "#ff5252", "#40e0d0", "#ff80ab"}
		for i := 0; i < 4; i++ {
			fx, fy := 36+i*62, 7+(i%2)*5
			beg := itoa(i) + ".1s"
			// Rocket launch streak rising to burst point
			sb.WriteString(`<rect x="` + itoa(fx) + `" y="` + itoa(skyH) + `" width="1" height="3" fill="#fff59d" opacity="0"><animate attributeName="y" values="` + itoa(skyH) + `;` + itoa(fy) + `;` + itoa(fy) + `" keyTimes="0;.28;1" dur="3.6s" begin="` + beg + `" repeatCount="indefinite"/><animate attributeName="opacity" values="1;1;0;0" keyTimes="0;.26;.3;1" dur="3.6s" begin="` + beg + `" repeatCount="indefinite"/></rect>`)
			// Expanding starburst pixels
			sb.WriteString(`<g transform="translate(` + itoa(fx) + ` ` + itoa(fy) + `)"><g opacity="0"><animate attributeName="opacity" values="0;0;1;1;0" keyTimes="0;.26;.32;.72;1" dur="3.6s" begin="` + beg + `" repeatCount="indefinite"/><animateTransform attributeName="transform" type="scale" values=".2;.2;1.35;1.6" keyTimes="0;.26;.75;1" dur="3.6s" begin="` + beg + `" repeatCount="indefinite"/>`)
			sb.WriteString(`<path fill="` + fwCols[i] + `" d="M0 -4h1v2h-1zM0 2h1v2h-1zM-4 0h2v1h-2zM2 0h2v1h-2zM-3 -3h1v1h-1zM3 -3h1v1h-1zM-3 3h1v1h-1zM3 3h1v1h-1z"/><rect x="0" y="0" width="1" height="1" fill="#ffffff"/></g></g>`)
		}
		// Warm festive lantern string along eaves
		sb.WriteString(`<rect x="` + itoa(mapX) + `" y="` + itoa(skyH-2) + `" width="` + itoa(ViewW*tilePx) + `" height="1" fill="#5d4037" opacity=".7"/>`)
		for x := mapX + 6; x < viewPW-6; x += 12 {
			lc := "#ffd76a"
			if (x/12)%2 == 1 {
				lc = "#ff8a65"
			}
			sb.WriteString(`<rect x="` + itoa(x) + `" y="` + itoa(skyH-2) + `" width="2" height="2" fill="` + lc + `"><animate attributeName="opacity" values="1;.45;1" dur="1.8s" begin="-` + itoa((x/12)%4) + `00ms" repeatCount="indefinite"/></rect>`)
		}
	}

	// ---- ground: grass everywhere, then runs of water and sand, then auto-roads
	sb.WriteString(`<rect x="` + itoa(mapX) + `" y="` + itoa(mapY) + `" width="` + itoa(ViewW*tilePx) + `" height="` + itoa(ViewH*tilePx) + `" fill="url(#grass)"/>`)
	for r := 0; r < ViewH; r++ {
		for c := 0; c < ViewW; {
			t := terr[r][c]
			if t != TWater && t != TSand {
				c++
				continue
			}
			end := c
			for end < ViewW && terr[r][end] == t {
				end++
			}
			fill := "url(#water)"
			if t == TSand {
				fill = "url(#sand)"
			}
			sb.WriteString(`<rect x="` + itoa(mapX+c*tilePx) + `" y="` + itoa(mapY+r*tilePx) + `" width="` + itoa((end-c)*tilePx) + `" height="16" fill="` + fill + `"/>`)
			c = end
		}
	}
	if hasAnyStruct {
		for r := 0; r < ViewH; r++ {
			for c := 0; c < ViewW; c++ {
				if !buildableTerrain(terr[r][c]) {
					continue
				}
				ri, ci := r+1, c+1
				isRoad := hasStruct[ri][ci]
				if !isRoad {
					adj := 0
					if hasStruct[ri-1][ci] {
						adj++
					}
					if hasStruct[ri+1][ci] {
						adj++
					}
					if hasStruct[ri][ci-1] {
						adj++
					}
					if hasStruct[ri][ci+1] {
						adj++
					}
					if adj >= 2 {
						isRoad = true
					}
				}
				if isRoad {
					sb.WriteString(`<rect x="` + itoa(mapX+c*tilePx) + `" y="` + itoa(mapY+r*tilePx) + `" width="16" height="16" fill="url(#road)"/>`)
				}
			}
		}
	}
	// Glinting white wave crests on water
	shimmer := 0
	for r := 0; r < ViewH && shimmer < 14; r++ {
		for c := 0; c < ViewW && shimmer < 14; c++ {
			if terr[r][c] == TWater && (ox+c+oy+r)%3 == 0 {
				x, y := mapX+c*tilePx+2+(c*5)%8, mapY+r*tilePx+4+(r*3)%8
				sb.WriteString(`<rect x="` + itoa(x) + `" y="` + itoa(y) + `" width="4" height="1" fill="#ffffff" opacity="0"><animate attributeName="opacity" values="0;.75;0" dur="2.2s" begin="` + itoa(shimmer%4) + `.2s" repeatCount="indefinite"/></rect>`)
				shimmer++
			}
		}
	}

	// ---- planted crop plots (soil + swaying stage sprites + ripe harvest sparkles)
	for i, p := range ps {
		x, y := px(p.X), py(p.Y)
		if p.Watered {
			use(&sb, "soil_wet", x, y)
		} else {
			use(&sb, "soil", x, y)
		}
		st := plotStage(p, now)
		beg := "-" + itoa(i%5) + "00ms"
		switch st {
		case 0:
			sb.WriteString(`<use href="#sprout" x="` + itoa(x) + `" y="` + itoa(y) + `"><animateTransform attributeName="transform" type="translate" values="0 0;0 -.4;0 0" dur="2.6s" begin="` + beg + `" repeatCount="indefinite"/></use>`)
		case 1:
			sb.WriteString(`<use href="#growing" x="` + itoa(x) + `" y="` + itoa(y) + `"><animateTransform attributeName="transform" type="translate" values="0 0;.5 0;0 0;-.5 0;0 0" dur="3.2s" begin="` + beg + `" repeatCount="indefinite"/></use>`)
		default:
			sb.WriteString(`<use href="#` + cropRipeName(p.Crop) + `" x="` + itoa(x) + `" y="` + itoa(y) + `"><animateTransform attributeName="transform" type="translate" values="0 0;.6 0;0 0;-.6 0;0 0" dur="2.8s" begin="` + beg + `" repeatCount="indefinite"/></use>`)
			// Golden ready-to-harvest sparkle
			sb.WriteString(`<path fill="#fff176" d="M` + itoa(x+12) + ` ` + itoa(y+2) + `h1v3h-1zM` + itoa(x+11) + ` ` + itoa(y+3) + `h3v1h-3z" opacity=".1"><animate attributeName="opacity" values=".1;1;.1" dur="1.4s" begin="` + beg + `" repeatCount="indefinite"/></path>`)
		}
		if p.Watered && st < 2 {
			sb.WriteString(`<rect x="` + itoa(x+2) + `" y="` + itoa(y+12) + `" width="1" height="2" fill="#64b5f6" opacity=".2"><animate attributeName="opacity" values=".2;.9;.2" dur="2s" begin="` + beg + `" repeatCount="indefinite"/></rect>`)
		}
	}

	// ---- terrain sprites + rare landmark sparkles
	lmColors := [numLandmarks]string{"", "#a5ff66", "#ffe066", "#ff85c0", "#80e5ff"}
	for r := 0; r < ViewH; r++ {
		for c := 0; c < ViewW; c++ {
			x, y := mapX+c*tilePx, mapY+r*tilePx
			t := terr[r][c]
			switch t {
			case TForest:
				switch treeStage(ox+c, oy+r, now) {
				case 0:
					use(&sb, "stump", x, y)
				case 1:
					sb.WriteString(`<use href="#sapling" x="` + itoa(x) + `" y="` + itoa(y) + `"><animateTransform attributeName="transform" type="translate" values="0 0;.4 0;0 0" dur="3s" repeatCount="indefinite"/></use>`)
				default:
					use(&sb, "tree", x, y)
				}
			case TMountain:
				use(&sb, "mountain", x, y)
				if rockMined(ox+c, oy+r, now) {
					sb.WriteString(`<rect x="` + itoa(x+5) + `" y="` + itoa(y+10) + `" width="5" height="2" fill="#424242" opacity=".7"/>`)
				}
			case TFlowers:
				use(&sb, "flowers", x, y)
			}
			if lm := landmarkOnTile(ox+c, oy+r, t); lm != LNone {
				sb.WriteString(`<path fill="` + lmColors[lm] + `" d="M` + itoa(x+7) + ` ` + itoa(y+3) + `h1v3h-1zM` + itoa(x+6) + ` ` + itoa(y+4) + `h3v1h-3z" opacity=".2"><animate attributeName="opacity" values=".2;1;.2" dur="1.6s" begin="-` + itoa((r+c)%5) + `00ms" repeatCount="indefinite"/></path>`)
			}
		}
	}

	// ---- player-placed valley sandbox blocks
	for ccy := cy0; ccy <= cy1; ccy++ {
		base := ccy * chunkCols
		for ccx := cx0; ccx <= cx1; ccx++ {
			for _, wb := range chunkWorldBlocks[base+ccx] {
				if !inView(wb.X, wb.Y) {
					continue
				}
				x, y := px(wb.X), py(wb.Y)
				switch wb.Kind {
				case BFence:
					sb.WriteString(`<rect x="` + itoa(x+2) + `" y="` + itoa(y+5) + `" width="12" height="2" fill="` + shadeIf("#a0703c", night) + `"/><rect x="` + itoa(x+2) + `" y="` + itoa(y+10) + `" width="12" height="2" fill="` + shadeIf("#a0703c", night) + `"/><rect x="` + itoa(x+3) + `" y="` + itoa(y+3) + `" width="2" height="11" fill="` + shadeIf("#6d4c33", night) + `"/><rect x="` + itoa(x+11) + `" y="` + itoa(y+3) + `" width="2" height="11" fill="` + shadeIf("#6d4c33", night) + `"/>`)
				case BPath:
					sb.WriteString(`<rect x="` + itoa(x) + `" y="` + itoa(y) + `" width="16" height="16" fill="` + shadeIf("#a89f91", night) + `"/><rect x="` + itoa(x) + `" y="` + itoa(y+5) + `" width="16" height="1" fill="` + shadeIf("#857b6e", night) + `"/><rect x="` + itoa(x) + `" y="` + itoa(y+11) + `" width="16" height="1" fill="` + shadeIf("#857b6e", night) + `"/>`)
				case BWall:
					sb.WriteString(`<rect x="` + itoa(x) + `" y="` + itoa(y+1) + `" width="16" height="2" fill="` + shadeIf("#b0b6bd", night) + `"/><rect x="` + itoa(x) + `" y="` + itoa(y+3) + `" width="16" height="13" fill="` + shadeIf("#8a8f96", night) + `"/><rect x="` + itoa(x) + `" y="` + itoa(y+8) + `" width="16" height="1" fill="` + shadeIf("#5f646b", night) + `"/>`)
				case BWoodWall:
					sb.WriteString(`<rect x="` + itoa(x) + `" y="` + itoa(y+1) + `" width="16" height="2" fill="` + shadeIf("#c08a50", night) + `"/><rect x="` + itoa(x) + `" y="` + itoa(y+3) + `" width="16" height="13" fill="` + shadeIf("#8a5a2b", night) + `"/><rect x="` + itoa(x) + `" y="` + itoa(y+7) + `" width="16" height="1" fill="` + shadeIf("#5d3a1a", night) + `"/><rect x="` + itoa(x) + `" y="` + itoa(y+12) + `" width="16" height="1" fill="` + shadeIf("#5d3a1a", night) + `"/>`)
				case BWoodFloor:
					sb.WriteString(`<rect x="` + itoa(x) + `" y="` + itoa(y) + `" width="16" height="16" fill="` + shadeIf("#b8854c", night) + `"/><rect x="` + itoa(x) + `" y="` + itoa(y+4) + `" width="16" height="1" fill="` + shadeIf("#8a5a2b", night) + `"/><rect x="` + itoa(x) + `" y="` + itoa(y+8) + `" width="16" height="1" fill="` + shadeIf("#8a5a2b", night) + `"/><rect x="` + itoa(x) + `" y="` + itoa(y+12) + `" width="16" height="1" fill="` + shadeIf("#8a5a2b", night) + `"/>`)
				case BBrickWall:
					sb.WriteString(`<rect x="` + itoa(x) + `" y="` + itoa(y+1) + `" width="16" height="2" fill="` + shadeIf("#d96b52", night) + `"/><rect x="` + itoa(x) + `" y="` + itoa(y+3) + `" width="16" height="13" fill="` + shadeIf("#b54836", night) + `"/><rect x="` + itoa(x) + `" y="` + itoa(y+7) + `" width="16" height="1" fill="` + shadeIf("#d8cbb8", night) + `"/><rect x="` + itoa(x) + `" y="` + itoa(y+11) + `" width="16" height="1" fill="` + shadeIf("#d8cbb8", night) + `"/>`)
				case BDoor:
					sb.WriteString(`<rect x="` + itoa(x+2) + `" y="` + itoa(y+1) + `" width="12" height="15" fill="` + shadeIf("#5d3a1a", night) + `"/><rect x="` + itoa(x+4) + `" y="` + itoa(y+3) + `" width="8" height="13" fill="` + shadeIf("#a0703c", night) + `"/><rect x="` + itoa(x+10) + `" y="` + itoa(y+9) + `" width="1" height="2" fill="#f2c14e"/>`)
				case BLamp, BTorch:
					if night {
						sb.WriteString(`<rect x="` + itoa(x+2) + `" y="` + itoa(y+2) + `" width="12" height="12" fill="#ffd76a" opacity=".25"/>`)
					}
					sb.WriteString(`<rect x="` + itoa(x+7) + `" y="` + itoa(y+6) + `" width="2" height="9" fill="#5d4037"/><rect x="` + itoa(x+6) + `" y="` + itoa(y+3) + `" width="4" height="4" fill="#ff9800"/><rect x="` + itoa(x+7) + `" y="` + itoa(y+4) + `" width="2" height="2" fill="#fff176"/>`)
				case BCampfire:
					if night {
						sb.WriteString(`<rect x="` + itoa(x) + `" y="` + itoa(y) + `" width="16" height="16" fill="#ff9800" opacity=".25"/>`)
					}
					sb.WriteString(`<rect x="` + itoa(x+3) + `" y="` + itoa(y+11) + `" width="10" height="3" fill="#5d3a1a"/><rect x="` + itoa(x+5) + `" y="` + itoa(y+6) + `" width="6" height="6" fill="#ff5722"><animate attributeName="y" values="` + itoa(y+6) + `;` + itoa(y+5) + `;` + itoa(y+6) + `" dur="0.8s" repeatCount="indefinite"/></rect><rect x="` + itoa(x+6) + `" y="` + itoa(y+7) + `" width="4" height="4" fill="#ffeb3b"/>`)
				case BWater:
					sb.WriteString(`<rect x="` + itoa(x+1) + `" y="` + itoa(y+1) + `" width="14" height="14" fill="` + pal['W'] + `"/><rect x="` + itoa(x+3) + `" y="` + itoa(y+5) + `" width="5" height="1" fill="` + pal['w'] + `"/>`)
				case BFlowers:
					sb.WriteString(`<rect x="` + itoa(x+4) + `" y="` + itoa(y+5) + `" width="2" height="2" fill="#e74c3c"/><rect x="` + itoa(x+10) + `" y="` + itoa(y+4) + `" width="2" height="2" fill="#f1c40f"/><rect x="` + itoa(x+7) + `" y="` + itoa(y+10) + `" width="2" height="2" fill="#ab47bc"/>`)
				case BTree:
					sb.WriteString(`<rect x="` + itoa(x+7) + `" y="` + itoa(y+10) + `" width="2" height="5" fill="#6d4c33"/><rect x="` + itoa(x+3) + `" y="` + itoa(y+3) + `" width="10" height="7" fill="` + pal['t'] + `"/>`)
				case BSign:
					sb.WriteString(`<rect x="` + itoa(x+7) + `" y="` + itoa(y+9) + `" width="2" height="6" fill="#6d4c33"/><rect x="` + itoa(x+2) + `" y="` + itoa(y+3) + `" width="12" height="7" fill="` + shadeIf("#c08a50", night) + `"/><rect x="` + itoa(x+4) + `" y="` + itoa(y+5) + `" width="8" height="1" fill="#4e342e"/><rect x="` + itoa(x+4) + `" y="` + itoa(y+7) + `" width="6" height="1" fill="#4e342e"/>`)
				}
			}
		}
	}

	// ---- construction sites with animated progress bar & builder hammer spark
	for i, s := range ss {
		x, y := px(s.X), py(s.Y)
		use(&sb, "scaffold", x, y)
		var need, paid int64
		for r := 0; r < numRes; r++ {
			need += s.Need[r]
			paid += s.Paid[r]
		}
		w := 0
		if need > 0 {
			w = int(14 * paid / need)
		}
		sb.WriteString(`<rect x="` + itoa(x+1) + `" y="` + itoa(y+14) + `" width="14" height="2" fill="#00000088"/><rect x="` + itoa(x+1) + `" y="` + itoa(y+14) + `" width="` + itoa(w) + `" height="2" fill="#f2c14e"/>`)
		sb.WriteString(`<rect x="` + itoa(x+7) + `" y="` + itoa(y+5) + `" width="2" height="1" fill="#ffe082" opacity="0"><animate attributeName="opacity" values="0;1;0;0" dur="1.6s" begin="-` + itoa(i%4) + `00ms" repeatCount="indefinite"/><animate attributeName="y" values="` + itoa(y+6) + `;` + itoa(y+3) + `" dur="1.6s" begin="-` + itoa(i%4) + `00ms" repeatCount="indefinite"/></rect>`)
	}

	// ---- buildings & rich pixel-art animations
	for _, b := range bs {
		x, y := px(b.X), py(b.Y)
		if b.Kind == House && b.Tier >= 1 {
			use(&sb, "manor", x, y)
		} else {
			use(&sb, kindSpriteName(b.Kind), x, y)
		}
		// Stepped pixel-art warm lantern glow at night (no blurry circles!)
		if night && (b.Kind == House || b.Kind == Tavern || b.Kind == TownHall || b.Kind == Chapel) {
			sb.WriteString(`<g opacity=".22"><animate attributeName="opacity" values=".18;.28;.20;.26;.18" dur="3.4s" begin="-` + itoa(b.ID%5) + `00ms" repeatCount="indefinite"/><rect x="` + itoa(x+2) + `" y="` + itoa(y+7) + `" width="12" height="7" fill="#ffd76a"/><rect x="` + itoa(x+4) + `" y="` + itoa(y+9) + `" width="8" height="4" fill="#fff176"/></g>`)
		}
		switch b.Kind {
		case House:
			pixelSmoke(&sb, x+11, y+1, b.ID)
		case Tavern:
			pixelSmoke(&sb, x+3, y+1, b.ID)
			// Flickering golden tavern sign lantern
			sb.WriteString(`<rect x="` + itoa(x+7) + `" y="` + itoa(y+8) + `" width="2" height="2" fill="#ffd76a" opacity=".5"><animate attributeName="opacity" values=".4;1;.6;1;.4" dur="2.1s" repeatCount="indefinite"/></rect>`)
		case TownHall:
			pixelSmoke(&sb, x+3, y+2, b.ID)
			// Waving royal crimson banner flag on the spire
			sb.WriteString(`<path fill="#e53935" d="M` + itoa(x+8) + ` ` + itoa(y) + `h3v2h-3z"><animateTransform attributeName="transform" type="translate" values="0 0;1 0;0 0" dur="1.4s" repeatCount="indefinite"/></path>`)
		case Windmill:
			sb.WriteString(`<g transform="translate(` + itoa(x+8) + ` ` + itoa(y+5) + `)"><g><animateTransform attributeName="transform" type="rotate" from="0" to="360" dur="7s" repeatCount="indefinite"/><use href="#sails" x="-8" y="-8"/></g></g>`)
		case Sawmill:
			// Glinting spinning sawblade pixel
			sb.WriteString(`<rect x="` + itoa(x+4) + `" y="` + itoa(y+8) + `" width="1" height="1" fill="#ffffff"><animate attributeName="opacity" values="1;.1;1" dur=".4s" repeatCount="indefinite"/></rect>`)
		case Well:
			// Rippling well water highlight
			sb.WriteString(`<rect x="` + itoa(x+6) + `" y="` + itoa(y+9) + `" width="3" height="1" fill="#bbdefb" opacity=".2"><animate attributeName="opacity" values=".2;.9;.2" dur="2.4s" repeatCount="indefinite"/></rect>`)
		case Statue:
			// Golden monument glint
			sb.WriteString(`<rect x="` + itoa(x+7) + `" y="` + itoa(y+2) + `" width="2" height="1" fill="#ffffff" opacity="0"><animate attributeName="opacity" values="0;0;.95;0;0" keyTimes="0;.4;.5;.6;1" dur="4s" repeatCount="indefinite"/></rect>`)
		}
	}

	// ---- wandering merchant camp with animated lantern banner
	if showMerchant {
		mx, my := px(merch.X), py(merch.Y)
		use(&sb, "merchant", mx, my)
		sb.WriteString(`<path fill="#ffd76a" d="M` + itoa(mx+7) + ` ` + itoa(my) + `h2v2h-2z"><animate attributeName="opacity" values="1;.3;1" dur="1.1s" repeatCount="indefinite"/></path>`)
	}

	// ---- focused tile cursor (for building plaque pages)
	if focusX >= 0 && inView(focusX, focusY) {
		sb.WriteString(`<rect x="` + itoa(px(focusX)) + `" y="` + itoa(py(focusY)) + `" width="16" height="16" fill="none" stroke="#ffeb3b" stroke-width="1"><animate attributeName="opacity" values="1;.3;1" dur="1.4s" repeatCount="indefinite"/></rect>`)
	}

	// ---- villagers: Y-sort (painter's order) so southern villagers stand in front,
	// then draw shadows, trails, stride/work animations, and speech bubbles on top.
	for i := 1; i < len(folk); i++ {
		for j := i; j > 0 && folk[j].y < folk[j-1].y; j-- {
			folk[j], folk[j-1] = folk[j-1], folk[j]
		}
	}
	for i, f := range folk {
		beg := "-" + itoa(i%5) + "00ms"
		if f.moving {
			x1 := clamp(px(f.v.FromX)+8, mapX, mapX+ViewW*tilePx)
			y1 := clamp(py(f.v.FromY)+8, mapY, mapY+ViewH*tilePx)
			x2 := clamp(px(f.v.X)+8, mapX, mapX+ViewW*tilePx)
			y2 := clamp(py(f.v.Y)+8, mapY, mapY+ViewH*tilePx)
			sb.WriteString(`<line x1="` + itoa(x1) + `" y1="` + itoa(y1) + `" x2="` + itoa(x2) + `" y2="` + itoa(y2) + `" stroke="#ffffff" stroke-width=".7" stroke-dasharray="2 2" opacity=".55"><animate attributeName="stroke-dashoffset" from="4" to="0" dur="1s" repeatCount="indefinite"/></line>`)
		}
		if f.focus {
			sb.WriteString(`<rect x="` + itoa(f.x) + `" y="` + itoa(f.y+3) + `" width="16" height="16" fill="none" stroke="#ffeb3b" stroke-width="1"><animate attributeName="opacity" values="1;.3;1" dur="1.4s" repeatCount="indefinite"/></rect>`)
		}
		// Ground pixel shadow under boots
		sb.WriteString(`<rect x="` + itoa(f.x+5) + `" y="` + itoa(f.y+15) + `" width="6" height="1" fill="#000000" opacity=".32"/>`)
		// Expressive animation by activity state
		switch {
		case f.moving:
			// Brisk walk stride + dust puff
			sb.WriteString(`<g transform="translate(` + itoa(f.x+8) + ` ` + itoa(f.y+14) + `)"><g><animateTransform attributeName="transform" type="rotate" values="-5;5;-5" dur=".45s" begin="` + beg + `" repeatCount="indefinite"/><use href="#` + f.defID + `" x="-8" y="-14"><animateTransform attributeName="transform" type="translate" values="0 0;0 -1.2;0 0" dur=".45s" begin="` + beg + `" repeatCount="indefinite"/></use></g></g>`)
			sb.WriteString(`<rect x="` + itoa(f.x+4) + `" y="` + itoa(f.y+14) + `" width="2" height="1" fill="#e0d6c3" opacity="0"><animate attributeName="opacity" values=".7;0" dur=".6s" repeatCount="indefinite"/><animate attributeName="x" values="` + itoa(f.x+5) + `;` + itoa(f.x+2) + `" dur=".6s" repeatCount="indefinite"/></rect>`)
		case f.v.Job != noJob:
			// Rhythmic work swing + popping work spark (green when ready to collect!)
			sb.WriteString(`<g transform="translate(` + itoa(f.x+8) + ` ` + itoa(f.y+13) + `)"><g><animateTransform attributeName="transform" type="rotate" values="0;6;0;-3;0" dur="1.1s" begin="` + beg + `" repeatCount="indefinite"/><use href="#` + f.defID + `" x="-8" y="-13"/></g></g>`)
			dotCol := "#f2c14e"
			if !now.Before(f.v.JobEnd) {
				dotCol = "#52e078"
			}
			sb.WriteString(`<path fill="` + dotCol + `" d="M` + itoa(f.x+12) + ` ` + itoa(f.y+5) + `h2v1h-2zM` + itoa(f.x+13) + ` ` + itoa(f.y+4) + `h1v3h-1z" opacity="0"><animate attributeName="opacity" values="0;1;0" dur="1.1s" begin="` + beg + `" repeatCount="indefinite"/></path>`)
		default:
			// Gentle idle breathing
			sb.WriteString(`<use href="#` + f.defID + `" x="` + itoa(f.x) + `" y="` + itoa(f.y) + `"><animateTransform attributeName="transform" type="translate" values="0 0;0 -.6;0 0" dur="2.2s" begin="` + beg + `" repeatCount="indefinite"/></use>`)
		}
	}
	// Top overlay pass for animated pixel speech bubbles so they are never occluded by adjacent villagers.
	for i, f := range folk {
		if !recentSpeaker(f.v, now) {
			continue
		}
		beg := "-" + itoa(i%5) + "00ms"
		bx, by := f.x+4, f.y-6
		if by < mapY {
			by = mapY
		}
		sb.WriteString(`<g><animateTransform attributeName="transform" type="translate" values="0 0;0 -1;0 0" dur="1.6s" begin="` + beg + `" repeatCount="indefinite"/>`)
		sb.WriteString(`<rect x="` + itoa(bx) + `" y="` + itoa(by) + `" width="9" height="5" fill="#ffffff" stroke="#2b2b2b" stroke-width=".5"/>`)
		sb.WriteString(`<rect x="` + itoa(bx+3) + `" y="` + itoa(by+5) + `" width="2" height="1" fill="#ffffff"/>`)
		sb.WriteString(`<rect x="` + itoa(bx+2) + `" y="` + itoa(by+2) + `" width="1" height="1" fill="#2b2b2b"><animate attributeName="opacity" values="1;.2;1" dur="1.2s" repeatCount="indefinite"/></rect>`)
		sb.WriteString(`<rect x="` + itoa(bx+4) + `" y="` + itoa(by+2) + `" width="1" height="1" fill="#2b2b2b"><animate attributeName="opacity" values=".2;1;.2" dur="1.2s" repeatCount="indefinite"/></rect>`)
		sb.WriteString(`<rect x="` + itoa(bx+6) + `" y="` + itoa(by+2) + `" width="1" height="1" fill="#2b2b2b"><animate attributeName="opacity" values="1;.2;1" dur="1.2s" begin="-.4s" repeatCount="indefinite"/></rect></g>`)
	}

	// ---- seasonal ambient life: figure-8 fireflies & wind-drifting autumn leaves
	if night && weather == Clear && (season == Spring || season == Summer) {
		for i := 0; i < 12; i++ {
			fx := mapX + 10 + (i*39)%(ViewW*tilePx-20)
			fy := mapY + 12 + (i*27)%(ViewH*tilePx-24)
			sb.WriteString(`<rect x="` + itoa(fx) + `" y="` + itoa(fy) + `" width="1.5" height="1.5" fill="#d9ff66" opacity="0"><animate attributeName="opacity" values="0;.95;.2;.9;0" dur="` + itoa(3+i%3) + `s" begin="-` + itoa(i%6) + `00ms" repeatCount="indefinite"/><animateTransform attributeName="transform" type="translate" values="0 0;5 -4;2 -8;-4 -5;0 0" dur="` + itoa(6+i%3) + `s" repeatCount="indefinite"/></rect>`)
		}
	}
	if season == Autumn && weather == Clear {
		leafCols := [3]string{"#e67e22", "#f1c40f", "#d35400"}
		for i := 0; i < 16; i++ {
			lx := mapX + (i*29)%(ViewW*tilePx)
			durL := itoa(7+i%4) + "s"
			begL := "-" + itoa(i%7) + "s"
			sb.WriteString(`<rect x="0" y="0" width="2" height="1" fill="` + leafCols[i%3] + `" opacity=".9"><animateTransform attributeName="transform" type="translate" values="` + itoa(lx) + ` ` + itoa(mapY-2) + `;` + itoa(lx+10) + ` ` + itoa(mapY+54) + `;` + itoa(lx-6) + ` ` + itoa(mapY+110) + `;` + itoa(lx+8) + ` ` + itoa(viewPH) + `" dur="` + durL + `" begin="` + begL + `" repeatCount="indefinite"/></rect>`)
		}
	}

	// ---- weather veil and diagonal wind-blown particles
	if weather != Clear {
		sb.WriteString(`<rect x="` + itoa(mapX) + `" y="` + itoa(mapY) + `" width="` + itoa(ViewW*tilePx) + `" height="` + itoa(ViewH*tilePx) + `" fill="#1d3550" opacity=".18"/>`)
	}
	switch weather {
	case Rain:
		for i := 0; i < 42; i++ {
			rx := mapX + (i*37)%(ViewW*tilePx)
			sb.WriteString(`<line x1="` + itoa(rx) + `" y1="0" x2="` + itoa(rx-2) + `" y2="4" stroke="#cfe3ff" stroke-width=".6" opacity=".7"><animateTransform attributeName="transform" type="translate" from="0 ` + itoa(mapY-4) + `" to="-14 ` + itoa(viewPH) + `" dur="` + itoa(1+i%2) + `s" begin="-` + itoa(i%9) + `.` + itoa(i%7) + `s" repeatCount="indefinite"/></line>`)
		}
	case Snow:
		for i := 0; i < 38; i++ {
			sx := mapX + (i*29)%(ViewW*tilePx)
			durS := itoa(6+i%4) + "s"
			begS := "-" + itoa(i%8) + "s"
			sb.WriteString(`<rect x="0" y="0" width="1.2" height="1.2" fill="#ffffff" opacity=".9"><animateTransform attributeName="transform" type="translate" values="` + itoa(sx) + ` ` + itoa(mapY-2) + `;` + itoa(sx+6) + ` ` + itoa(mapY+55) + `;` + itoa(sx-4) + ` ` + itoa(mapY+110) + `;` + itoa(sx+5) + ` ` + itoa(viewPH) + `" dur="` + durS + `" begin="` + begS + `" repeatCount="indefinite"/></rect>`)
		}
	}

	// ---- coordinates: every other column and row
	for c := 0; c < ViewW; c += 2 {
		sb.WriteString(label(mapX+c*tilePx+3, mapY-2, itoa(ox+c)))
	}
	for r := 0; r < ViewH; r += 2 {
		sb.WriteString(label(1, mapY+r*tilePx+10, itoa(oy+r)))
	}
	sb.WriteString(`</svg>`)
	return sb.String()
}

func label(x, y int, s string) string {
	return `<text x="` + itoa(x) + `" y="` + itoa(y) + `" font-family="monospace" font-size="6" fill="#ffffff" stroke="#00000099" stroke-width=".4" paint-order="stroke">` + s + `</text>`
}

// pixelSmoke draws crisp stepped pixel-art chimney smoke drifting in the wind.
func pixelSmoke(sb *strings.Builder, x, y, seed int) {
	for i := 0; i < 3; i++ {
		begin := itoa((seed+i)%3) + "." + itoa(i*3) + "s"
		sb.WriteString(`<rect x="` + itoa(x) + `" y="` + itoa(y) + `" width="2" height="2" fill="#eceff1" opacity="0"><animateTransform attributeName="transform" type="translate" values="0 0;2 -4;4 -9;6 -13" dur="3.3s" begin="` + begin + `" repeatCount="indefinite"/><animate attributeName="opacity" values="0;.75;.45;0" dur="3.3s" begin="` + begin + `" repeatCount="indefinite"/></rect>`)
	}
}

// avatarSVG draws one villager large (128x128) with natural eye blinking,
// breathing, ground shadow and a drifting sky cloud.
func avatarSVG(l Look) string {
	return avatarSVGTiered(l, 0)
}

func avatarSVGTiered(l Look, toolTier int) string {
	skin := avatarHex(0, l.Skin)
	var sb strings.Builder
	sb.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="128" height="128" viewBox="0 0 16 16" shape-rendering="crispEdges">`)
	sb.WriteString(`<rect width="16" height="9" fill="#c8ecff"/><rect y="9" width="16" height="5" fill="#e9f5db"/><rect y="14" width="16" height="2" fill="#7ec850"/>`)
	sb.WriteString(`<rect x="0" y="1" width="4" height="1" fill="#ffffff" opacity=".8"><animateTransform attributeName="transform" type="translate" from="-4 0" to="17 0" dur="14s" repeatCount="indefinite"/></rect>`)
	sb.WriteString(`<rect x="5" y="14" width="6" height="1" fill="#5aa536"/>`)
	sb.WriteString(`<defs>`)
	writeAvatarTiered(&sb, "me", l, toolTier, false)
	sb.WriteString(`</defs><g><animateTransform attributeName="transform" type="translate" values="0 -1;0 -1.5;0 -1" dur="2.2s" repeatCount="indefinite"/><use href="#me"/>`)
	// Natural blink covering eyes (7,4) and (9,4) briefly every 4.2s
	sb.WriteString(`<path fill="` + skin + `" d="M7 4h1v1h-1zM9 4h1v1h-1z" opacity="0"><animate attributeName="opacity" values="0;0;1;0;0" keyTimes="0;.91;.94;.97;1" calcMode="discrete" dur="4.2s" repeatCount="indefinite"/></path></g></svg>`)
	return sb.String()
}

// wardrobeSVG renders a showcase strip of all 7 hats, each with its name, so
// villagers can preview cosmetics before buying.
func wardrobeSVG() string {
	const cols = 7
	const cellW = 24
	const w = cols * cellW
	const h = 34
	var sb strings.Builder
	sb.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="` + itoa(w*3) + `" height="` + itoa(h*3) + `" viewBox="0 0 ` + itoa(w) + ` ` + itoa(h) + `" shape-rendering="crispEdges">`)
	sb.WriteString(`<rect width="` + itoa(w) + `" height="` + itoa(h) + `" rx="3" fill="#1e222a"/>`)
	sb.WriteString(`<defs>`)
	for i := 0; i < numHats; i++ {
		l := Look{Skin: i % numSkins, Hair: i % numHairStyles, HairColor: i % numHairColors, Shirt: i % numClothColors, Pants: 5, Hat: i, Gloves: i % numGloves, Tool: i % numTools}
		writeAvatar(&sb, "w"+itoa(i), l, false)
	}
	sb.WriteString(`</defs>`)
	labels := [numHats]string{"none", "straw", "cap", "hood", "wizard", "flowers", "crown"}
	for i := 0; i < numHats; i++ {
		cx := i*cellW + 4
		sb.WriteString(`<rect x="` + itoa(cx-2) + `" y="3" width="20" height="20" rx="2" fill="#e9f3e1"/>`)
		sb.WriteString(`<rect x="` + itoa(cx-2) + `" y="20" width="20" height="3" fill="#7ec850"/>`)
		sb.WriteString(`<use href="#w` + itoa(i) + `" x="` + itoa(cx) + `" y="5"><animateTransform attributeName="transform" type="translate" values="0 0;0 -0.5;0 0" dur="1.8s" begin="-` + itoa(i%4) + `00ms" repeatCount="indefinite"/></use>`)
		sb.WriteString(`<text x="` + itoa(cx+8) + `" y="30" text-anchor="middle" font-family="monospace" font-size="4.5" fill="#d8dee9">` + labels[i] + `</text>`)
	}
	sb.WriteString(`</svg>`)
	return sb.String()
}

func svgImage(alt, svg string) string {
	return "![" + alt + "](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg)) + ")"
}
