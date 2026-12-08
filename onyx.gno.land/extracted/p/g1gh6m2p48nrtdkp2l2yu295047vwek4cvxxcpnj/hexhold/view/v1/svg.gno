package view

import (
	"encoding/base64"
	"strconv"
	"strings"

	"gno.land/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/engine/v2"
)

// Pointy-top hexes, 28 units wide and 32 tall; rows are 24 apart.
const (
	hexWidth = 28
	rowStep  = 24
)

var (
	terrainNames  = [...]string{"plain", "forest", "hill", "mountain", "gold", "crown"}
	terrainColors = [...]string{"#efe9d2", "#b5d3a0", "#dcc59b", "#8d8d8d", "#f3d36b", "#d4b3e6"}
	buildingMarks = [...]string{"", "K", "F", "T", "B"}
)

// PlayerColor spreads the players around the colour wheel by the golden angle,
// so neighbouring numbers never look alike. Player 1 is blue and the next
// three are red, green and purple, clear of the pale terrain colours.
func PlayerColor(p int) string {
	return "hsl(" + strconv.Itoa((p*137+83)%360) + ",65%,48%)"
}

// Map draws the world as a markdown image. Each hex shows its building (a
// letter) and its units, or with numbers set, its index instead. Hexes marked
// true get a red border.
//
// Markdown carries the picture as base64, which costs gas for every byte, so
// the SVG is kept small: colours are classes and each row is one group.
func Map(w *engine.World, marked []bool, numbers bool) string {
	radius := w.Radius()
	left, top := hexWidth*radius+16, rowStep*radius+20
	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="` + strconv.Itoa(-left) + " " + strconv.Itoa(-top) + " " +
		strconv.Itoa(2*left) + " " + strconv.Itoa(2*top) + `" width="` + strconv.Itoa(3*left) + `"><style>`)
	for t, color := range terrainColors {
		b.WriteString(".t" + strconv.Itoa(t) + "{fill:" + color + "}")
	}
	for p := 1; p <= w.NumPlayers(); p++ {
		b.WriteString(".p" + strconv.Itoa(p) + "{fill:" + PlayerColor(p) + "}")
	}
	b.WriteString(`use{stroke:#fff}.m{stroke:#d00000;stroke-width:3}text{font:bold 8px sans-serif;text-anchor:middle}</style>`)
	b.WriteString(`<defs><path id="h" d="M0-16l14 8v16l-14 8-14-8v-16z"/></defs>`)
	row := -radius - 1
	for i := 0; i < w.NumTiles(); i++ {
		t := w.Tile(i)
		q, r := w.Coord(i)
		if r != row {
			if row >= -radius {
				b.WriteString("</g>")
			}
			row = r
			b.WriteString(`<g transform="translate(0 ` + strconv.Itoa(rowStep*r) + `)">`)
		}
		x := strconv.Itoa(hexWidth*q + hexWidth/2*r)
		class := "t" + strconv.Itoa(t.Terrain)
		if t.Owner > 0 {
			class = "p" + strconv.Itoa(t.Owner)
		}
		if len(marked) > i && marked[i] {
			class += " m"
		}
		b.WriteString(`<use href="#h" x="` + x + `" class="` + class + `"/>`)
		label := ""
		switch {
		case numbers:
			label = strconv.Itoa(i)
		case t.Building > engine.NoBuilding && t.Building < len(buildingMarks):
			label = buildingMarks[t.Building]
		}
		if n := t.Units.Total(); n > 0 && !numbers {
			label += strconv.Itoa(n)
		}
		if label != "" {
			b.WriteString(`<text x="` + x + `" y="3">` + label + `</text>`)
		}
	}
	b.WriteString("</g></svg>")
	return Image("map", b.String())
}

// Legend explains the map's colours and letters. The colours are one image:
// gnoweb puts every image on its own line.
func Legend() string {
	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="540" height="18"><style>text{font:12px sans-serif;fill:#888}</style>`)
	for t, name := range terrainNames {
		x := strconv.Itoa(90 * t)
		b.WriteString(`<rect x="` + x + `" y="3" width="12" height="12" rx="2" fill="` + terrainColors[t] + `"/>` +
			`<text x="` + strconv.Itoa(90*t+18) + `" y="14">` + name + `</text>`)
	}
	b.WriteString("</svg>")
	return Image("terrain", b.String()) + "\n\nLetters are buildings (K keep, F farm, T tower, B barracks), numbers are units."
}

// Swatch is a small square in player p's colour.
func Swatch(p int) string {
	return Image("", `<svg xmlns="http://www.w3.org/2000/svg" width="12" height="12"><rect width="12" height="12" rx="2" fill="`+
		PlayerColor(p)+`"/></svg>`)
}

// Image is an SVG as a markdown image.
func Image(alt, svg string) string {
	return "![" + alt + "](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg)) + ")"
}
