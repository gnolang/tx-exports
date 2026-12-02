package relics

import (
	"crypto/sha256"
	"encoding/base64"
	"strconv"
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

var adjectives = []string{"Rusty", "Gilded", "Cursed", "Foaming", "Ancient", "Whispering", "Cracked", "Lucky", "Smoky", "Enchanted", "Drunken", "Royal"}
var items = []string{"Tankard", "Dagger", "Lute", "Bar Stool", "Dice", "Candle", "Key", "Map", "Barrel", "Horn", "Ring", "Lantern"}
var icons = []string{"🍺", "🗡️", "🪕", "🪑", "🎲", "🕯️", "🗝️", "🗺️", "🛢️", "📯", "💍", "🏮"}

// Backgrounds vary per relic; the frame colour says the rarity.
var backgrounds = [][2]string{
	{"#6b4a2b", "#24160c"}, {"#4d5b2e", "#1b2010"}, {"#5a2e2e", "#200f0f"},
	{"#2e4d5b", "#0f1b20"}, {"#4b3a63", "#18122a"}, {"#6b5a2b", "#241d0c"},
}

const (
	rarityCommon    = "Common"
	rarityRare      = "Rare"
	rarityLegendary = "Legendary"
)

func seed(id string) [32]byte {
	return sha256.Sum256([]byte("tavern-relics|" + id))
}

func rarityName(id string) string {
	b := seed(id)[0]
	switch {
	case b < 10: // ~4%
		return rarityLegendary
	case b < 56: // ~18%
		return rarityRare
	}
	return rarityCommon
}

// Rarity returns the rarity with its badge, e.g. "✨ Rare".
func Rarity(id string) string {
	switch rarityName(id) {
	case rarityLegendary:
		return "👑 Legendary"
	case rarityRare:
		return "✨ Rare"
	}
	return "Common"
}

func index(id string) int {
	n, err := strconv.Atoi(id)
	if err != nil || n <= 0 {
		return -1
	}
	return n - 1
}

func plainName(id string) string {
	i := index(id)
	if i < 0 {
		return "Unknown relic"
	}
	return adjectives[(i/len(items))%len(adjectives)] + " " + items[i%len(items)]
}

// Name returns the display name with its icon, e.g. "🍺 Rusty Tankard".
func Name(id string) string {
	i := index(id)
	if i < 0 {
		return "Unknown relic"
	}
	return icons[i%len(icons)] + " " + plainName(id)
}

// Art draws the relic as a 240x300 SVG card.
func Art(id string) string {
	i := index(id)
	if i < 0 {
		return ""
	}
	s := seed(id)
	bg := backgrounds[int(s[1])%len(backgrounds)]
	frame, sparkles := "#c9a36b", 4
	switch rarityName(id) {
	case rarityRare:
		frame, sparkles = "#8fc3ff", 9
	case rarityLegendary:
		frame, sparkles = "#ffd36b", 16
	}

	var sb strings.Builder
	sb.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 240 300" width="240" height="300">`)
	sb.WriteString(`<defs><radialGradient id="g" cx="50%" cy="38%" r="75%">`)
	sb.WriteString(`<stop offset="0" stop-color="` + bg[0] + `"/><stop offset="1" stop-color="` + bg[1] + `"/></radialGradient></defs>`)
	sb.WriteString(`<rect width="240" height="300" rx="18" fill="url(#g)"/>`)
	sb.WriteString(`<rect x="8" y="8" width="224" height="284" rx="12" fill="none" stroke="` + frame + `" stroke-width="3"/>`)
	for k := 0; k < sparkles; k++ {
		x := 20 + int(s[2+k%28])%200
		y := 20 + int(s[(5+k*3)%32])%180
		r := 1 + int(s[(9+k)%32])%3
		sb.WriteString(ufmt.Sprintf(`<circle cx="%d" cy="%d" r="%d" fill="%s" opacity="0.7"/>`, x, y, r, frame))
	}
	sb.WriteString(`<circle cx="120" cy="128" r="62" fill="` + frame + `" opacity="0.12"/>`)
	sb.WriteString(`<text x="120" y="130" font-size="84" text-anchor="middle" dominant-baseline="central">` + icons[i%len(icons)] + `</text>`)
	sb.WriteString(`<text x="120" y="232" font-family="Georgia,serif" font-size="18" fill="#f6ead8" text-anchor="middle">` + plainName(id) + `</text>`)
	sb.WriteString(`<text x="120" y="262" font-family="Helvetica,Arial,sans-serif" font-size="11" letter-spacing="3" fill="` + frame + `" text-anchor="middle">` + strings.ToUpper(rarityName(id)) + ` · #` + id + `</text>`)
	sb.WriteString(`</svg>`)
	return sb.String()
}

// ArtDataURI is Art as a data: URI, usable as a markdown image in gnoweb.
func ArtDataURI(id string) string {
	return "data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(Art(id)))
}
