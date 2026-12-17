package hearthstead

import (
	"chain"
	"strconv"
)

// Look is how a villager appears. Every field indexes one of the option
// lists below; the avatar sprite is assembled from layers at render time.
type Look struct {
	Skin, Hair, HairColor, Shirt, Pants, Hat, Gloves, Tool int
	Owned                                                  uint32 // bought cosmetics, one bit per premium item
}

const (
	numSkins       = 5
	numHairStyles  = 5
	numHairColors  = 6
	numClothColors = 8
	numHats        = 7
	numGloves      = 3
	numTools       = 5
)

// avatarOptions returns the human-readable option list for a Look slot
// (0=skin, 1=hair, 2=hairColor, 3=cloth, 4=hat, 5=gloves, 6=tool).
func avatarOptions(slot int) []string {
	switch slot {
	case 0:
		return []string{"light", "tan", "brown", "dark", "pale"}
	case 1:
		return []string{"short", "long", "bald", "spiky", "bun"}
	case 2:
		return []string{"brown", "black", "blond", "red", "grey", "violet"}
	case 3:
		return []string{"blue", "red", "green", "purple", "orange", "navy", "yellow", "white"}
	case 4:
		return []string{"none", "straw hat", "red cap", "green hood", "wizard hat", "flower crown", "golden crown"}
	case 5:
		return []string{"none", "leather gloves", "golden gloves"}
	case 6:
		return []string{"none", "axe", "pickaxe", "fishing rod", "hoe"}
	}
	return nil
}

// avatarHex returns the colour hex for a Look colour table
// (0=skin, 1=hair, 2=cloth, 3=hatPrimary, 4=hatAccent).
func avatarHex(table, i int) string {
	switch table {
	case 0:
		a := [numSkins]string{"#f1c27d", "#e0ac69", "#c68642", "#8d5524", "#ffdbac"}
		return a[i]
	case 1:
		a := [numHairColors]string{"#5d4037", "#2b2b2b", "#e6c07b", "#b5452b", "#9e9e9e", "#6a4ca8"}
		return a[i]
	case 2:
		a := [numClothColors]string{"#3f7fbf", "#c0392b", "#27ae60", "#8e44ad", "#e67e22", "#2c3e50", "#f1c40f", "#ecf0f1"}
		return a[i]
	case 3:
		a := [numHats]string{"", "#e3c06a", "#c0392b", "#2e7d32", "#4a3a8c", "#e91e63", "#f2c14e"}
		return a[i]
	case 4:
		a := [numHats]string{"", "#b8862f", "#8e2a20", "#1b5e20", "#f2c14e", "#ffeb3b", "#f2c14e"}
		return a[i]
	}
	return ""
}

func defaultLook(n int) Look {
	return Look{Skin: n % numSkins, Hair: n % 2, HairColor: n % numHairColors, Shirt: n % numClothColors, Pants: (n + 5) % 6, Tool: 1 + n%4}
}

// SetLook changes your villager's appearance by option index. Fancy items are
// bought the first time you wear them; some need a rank.
func SetLook(cur realm, skin, hair, hairColor, shirt, pants, hat, gloves, tool int) {
	applyLook(mustVillager(caller()), skin, hair, hairColor, shirt, pants, hat, gloves, tool)
}

// Dress changes your villager's appearance using human-readable option names
// (e.g. "light", "short", "brown", "blue", "navy", "straw hat", "none", "axe").
// Also accepts numeric indices as a fallback.
func Dress(cur realm, skin, hair, hairColor, shirt, pants, hat, gloves, tool string) {
	pick := func(val string, slot int, what string) int {
		list := avatarOptions(slot)
		for i, name := range list {
			if equalFold(name, val) {
				return i
			}
		}
		if n, err := strconv.Atoi(val); err == nil && n >= 0 && n < len(list) {
			return n
		}
		panic("unknown " + what + ": " + val)
	}
	applyLook(
		mustVillager(caller()),
		pick(skin, 0, "skin"),
		pick(hair, 1, "hair"),
		pick(hairColor, 2, "hair colour"),
		pick(shirt, 3, "shirt"),
		pick(pants, 3, "pants"),
		pick(hat, 4, "hat"),
		pick(gloves, 5, "gloves"),
		pick(tool, 6, "tool"),
	)
}

func applyLook(v *Villager, skin, hair, hairColor, shirt, pants, hat, gloves, tool int) {
	chk := func(n, size int, what string) {
		if n < 0 || n >= size {
			panic(what + " must be between 0 and " + strconv.Itoa(size-1))
		}
	}
	chk(skin, numSkins, "skin")
	chk(hair, numHairStyles, "hair")
	chk(hairColor, numHairColors, "hair colour")
	chk(shirt, numClothColors, "shirt")
	chk(pants, numClothColors, "pants")
	chk(hat, numHats, "hat")
	chk(gloves, numGloves, "gloves")
	chk(tool, numTools, "tool")
	type shopItem struct {
		slot  string
		index int
		gold  int64
		rank  int64
	}
	items := [4]shopItem{
		{slot: "hat", index: 4, gold: 50},
		{slot: "hat", index: 5, gold: 0, rank: 50},
		{slot: "hat", index: 6, gold: 200, rank: 600},
		{slot: "gloves", index: 2, gold: 30},
	}
	var cost int64
	var buy uint32
	for i, it := range items {
		wearing := (it.slot == "hat" && hat == it.index) || (it.slot == "gloves" && gloves == it.index)
		if !wearing || v.Look.Owned&(1<<uint(i)) != 0 {
			continue
		}
		if v.Rep < it.rank {
			panic("that needs the rank " + rankOf(it.rank) + " (" + i64(it.rank) + " reputation)")
		}
		cost += it.gold
		buy |= 1 << uint(i)
	}
	if v.Res[Gold] < cost {
		panic("that look costs " + i64(cost) + " gold")
	}
	v.Res[Gold] -= cost
	treasury[Gold] += cost
	owned := v.Look.Owned | buy
	v.Look = Look{Skin: skin, Hair: hair, HairColor: hairColor, Shirt: shirt, Pants: pants, Hat: hat, Gloves: gloves, Tool: tool, Owned: owned}
	chain.Emit("SetLook", "villager", v.Addr.String())
}

// ---------------------------------------------------------------- sprite layers

type layerRow struct {
	row int
	pat string
}

// avatarRows assembles the 16x16 bitmap layers of a look (used in tests).
func avatarRows(l Look) []string {
	rows := []string{
		"................", "................", "................",
		"......EEEE......", "......EaEa......", "......EEEE......",
		".......EE.......", ".....iiiiii.....", "....giiiiiig....",
		"....giiiiiig....", "......iiii......", "......JJJJ......",
		"......JJJJ......", "......J..J......", "......a..a......",
		"................",
	}
	hairL := [numHairStyles][]layerRow{
		{{2, "......HHHH......"}, {3, ".....H....H....."}},
		{{2, "......HHHH......"}, {3, ".....H....H....."}, {4, ".....H....H....."}, {5, ".....H....H....."}, {6, ".....H....H....."}},
		nil,
		{{1, "......H.H.H....."}, {2, ".....HHHHHH....."}},
		{{1, ".......HH......."}, {2, "......HHHH......"}, {3, ".....H....H....."}},
	}
	hatL := [numHats][]layerRow{
		nil,
		{{0, ".......hh......."}, {1, "......hhhh......"}, {2, "....hXXXXXXh...."}},
		{{1, "......hhhh......"}, {2, "......hhhhXX...."}},
		{{1, ".....hhhhhh....."}, {2, ".....hXXXXh....."}, {3, ".....h....h....."}, {4, ".....h....h....."}, {5, ".....h....h....."}},
		{{0, ".......hC......."}, {1, "......hhhh......"}, {2, "....hhhhhhhh...."}},
		{{2, "......ChChC....."}},
		{{1, "......C.C.C....."}, {2, "......CCCCC....."}},
	}
	toolL := [numTools][]layerRow{
		nil,
		{{6, "...........YY..."}, {7, "...........Yb..."}, {8, "............b..."}, {9, "............b..."}},
		{{6, "..........YYY..."}, {7, "...........b...."}, {8, "...........b...."}, {9, "...........b...."}},
		{{3, "............b..."}, {4, "............b..."}, {5, "...........b..e."}, {6, "...........b..e."}, {7, "...........b...."}},
		{{6, "..........YY...."}, {7, "...........b...."}, {8, "...........b...."}, {9, "...........b...."}},
	}
	apply := func(layer []layerRow) {
		for _, lr := range layer {
			b := []byte(rows[lr.row])
			for i := 0; i < len(lr.pat) && i < len(b); i++ {
				if lr.pat[i] != '.' {
					b[i] = lr.pat[i]
				}
			}
			rows[lr.row] = string(b)
		}
	}
	apply(hairL[l.Hair])
	apply(hatL[l.Hat])
	apply(toolL[l.Tool])
	return rows
}

// lookKey packs the visual parts of a Look into an int for sprite deduplication.
func lookKey(l Look) int {
	return ((((((l.Skin*8+l.Hair)*8+l.HairColor)*8+l.Shirt)*8+l.Pants)*8+l.Hat)*4+l.Gloves)*8 + l.Tool
}

// avatarColors maps the avatar's palette letters to this look's colours.
func avatarColors(l Look, night bool) map[byte]string {
	glove := avatarHex(0, l.Skin)
	switch l.Gloves {
	case 1:
		glove = "#7a5230"
	case 2:
		glove = "#f2c14e"
	}
	m := map[byte]string{
		'E': avatarHex(0, l.Skin), 'H': avatarHex(1, l.HairColor), 'i': avatarHex(2, l.Shirt),
		'J': avatarHex(2, l.Pants), 'g': glove, 'h': avatarHex(3, l.Hat), 'X': avatarHex(4, l.Hat),
		'C': avatarHex(4, l.Hat), 'Y': "#cfd8dc", 'a': "#2b2b2b", 'b': "#8a5a2b", 'e': "#ffffff",
	}
	if night {
		for k, v := range m {
			m[k] = shade(v)
		}
	}
	return m
}

// Pre-baked SVG path data matching avatarBody and the hair/hat/tool layers.
const (
	bodySkinPath  = "M6 3h4v1h-4zM6 4h1v1h-1zM8 4h1v1h-1zM6 5h4v1h-4zM7 6h2v1h-2z"
	bodyDarkPath  = "M7 4h1v1h-1zM9 4h1v1h-1zM6 14h1v1h-1zM9 14h1v1h-1z"
	bodyShirtPath = "M5 7h6v3h-6zM6 10h4v1h-4z"
	bodyGlovePath = "M4 8h1v2h-1zM11 8h1v2h-1z"
	bodyPantsPath = "M6 11h4v2h-4zM6 13h1v1h-1zM9 13h1v1h-1z"
)

func lookText(l Look) string {
	hc := avatarOptions(2)
	hs := avatarOptions(1)
	cn := avatarOptions(3)
	hn := avatarOptions(4)
	gn := avatarOptions(5)
	tn := avatarOptions(6)
	s := hc[l.HairColor] + " " + hs[l.Hair] + " hair, " + cn[l.Shirt] + " shirt, " + cn[l.Pants] + " trousers"
	if l.Hat > 0 {
		s += ", " + hn[l.Hat]
	}
	if l.Gloves > 0 {
		s += ", " + gn[l.Gloves]
	}
	if l.Tool > 0 {
		tname := tn[l.Tool]
		art := "a "
		if len(tname) > 0 && (tname[0] == 'a' || tname[0] == 'e' || tname[0] == 'i' || tname[0] == 'o' || tname[0] == 'u') {
			art = "an "
		}
		s += ", carrying " + art + tname
	}
	return s
}
