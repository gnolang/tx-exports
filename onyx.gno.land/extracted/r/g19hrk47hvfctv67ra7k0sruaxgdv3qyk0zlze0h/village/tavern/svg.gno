package tavern

// svg.gno draws the board as an isometric voxel village, rendered on-chain
// and embedded in gnoweb as an SVG data image.

import (
	"encoding/base64"
	"strconv"
	"strings"
)

// HatColors are the five gnome hat colours. A plot owner's colour comes from
// their address, so the same player looks the same everywhere. The web app
// uses the same list and the same rule.
var HatColors = []string{"#d6453d", "#5fa83a", "#3d6fd6", "#8a4fd6", "#2fb3a6"}
var hatShade = []string{"#9c2c27", "#3f7526", "#284c9c", "#5f3399", "#1f7d74"}

// HatIndex picks an owner's hat colour: the sum of the address bytes, mod 5.
func HatIndex(a address) int {
	s := a.String()
	sum := 0
	for i := 0; i < len(s); i++ {
		sum += int(s[i])
	}
	return sum % len(HatColors)
}

const (
	tileW  = 32 // diamond width
	tileH  = 16 // diamond height
	tileD  = 8  // block side depth
	houseW = 8  // half-width of a house cube
	houseH = 4  // half-height of a house cube top
	houseB = 10 // house wall height
	roofH  = 9  // roof peak above the cube top
	padX   = 16
	padTop = 28
)

func boardSVG() string {
	width := Size*tileW + 2*padX
	height := padTop + Size*tileH + tileD + 20
	ox := padX + Size*tileW/2

	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="`)
	b.WriteString(strconv.Itoa(width * 2))
	b.WriteString(`" height="`)
	b.WriteString(strconv.Itoa(height * 2))
	b.WriteString(`" viewBox="0 0 `)
	b.WriteString(strconv.Itoa(width))
	b.WriteString(" ")
	b.WriteString(strconv.Itoa(height))
	b.WriteString(`" shape-rendering="crispEdges"><defs>`)
	// Shapes are drawn once around (0,0), the top corner of a tile, then placed
	// with <use>. This keeps the render cheap enough for a gnoweb query.
	b.WriteString(blockDef("e", "#3c7333", "#2a5426", "#21451f"))
	b.WriteString(blockDef("o", "#4f9440", "#2f5e2a", "#244a21"))
	for i := range HatColors {
		b.WriteString(houseDef(i))
	}
	b.WriteString(`</defs><rect width="100%" height="100%" fill="#141a33"/>`)

	for y := 0; y < Size; y++ {
		for x := 0; x < Size; x++ {
			cx := strconv.Itoa(ox + (x-y)*tileW/2)
			cy := strconv.Itoa(padTop + (x+y)*tileH/2)
			p := plots[y*Size+x]
			id := "e"
			if p != nil {
				id = "o"
			}
			use(&b, id, cx, cy)
			if p != nil {
				use(&b, "h"+strconv.Itoa(HatIndex(p.Owner)), cx, cy)
			}
		}
	}
	b.WriteString("</svg>")
	return b.String()
}

func use(b *strings.Builder, id, x, y string) {
	b.WriteString(`<use xlink:href="#`)
	b.WriteString(id)
	b.WriteString(`" x="`)
	b.WriteString(x)
	b.WriteString(`" y="`)
	b.WriteString(y)
	b.WriteString(`"/>`)
}

// blockDef is a grass block: a diamond top and two shaded sides.
func blockDef(id, top, left, right string) string {
	var b strings.Builder
	b.WriteString(`<g id="` + id + `">`)
	poly(&b, top, 0, 0, tileW/2, tileH/2, 0, tileH, -tileW/2, tileH/2)
	poly(&b, left, -tileW/2, tileH/2, 0, tileH, 0, tileH+tileD, -tileW/2, tileH/2+tileD)
	poly(&b, right, 0, tileH, tileW/2, tileH/2, tileW/2, tileH/2+tileD, 0, tileH+tileD)
	b.WriteString("</g>")
	return b.String()
}

// houseDef is a wooden cube with a lit window and a roof in hat colour i.
func houseDef(i int) string {
	var b strings.Builder
	ty := tileH/2 - houseB
	b.WriteString(`<g id="h` + strconv.Itoa(i) + `">`)
	poly(&b, "#9a6a3e", -houseW, ty, 0, ty+houseH, 0, ty+houseH+houseB, -houseW, ty+houseB)
	poly(&b, "#7a5030", 0, ty+houseH, houseW, ty, houseW, ty+houseB, 0, ty+houseH+houseB)
	poly(&b, "#ffb547", 3, ty+houseH+1, 6, ty+houseH-1, 6, ty+houseH+3, 3, ty+houseH+5)
	poly(&b, HatColors[i], 0, ty-roofH, -houseW, ty, 0, ty+houseH)
	poly(&b, hatShade[i], 0, ty-roofH, 0, ty+houseH, houseW, ty)
	b.WriteString("</g>")
	return b.String()
}

func poly(b *strings.Builder, fill string, pts ...int) {
	b.WriteString(`<polygon fill="`)
	b.WriteString(fill)
	b.WriteString(`" points="`)
	for i := 0; i < len(pts); i += 2 {
		if i > 0 {
			b.WriteString(" ")
		}
		b.WriteString(strconv.Itoa(pts[i]))
		b.WriteString(",")
		b.WriteString(strconv.Itoa(pts[i+1]))
	}
	b.WriteString(`"/>`)
}

func boardImage() string {
	return "![The Tavern Deeds village: lit houses are owned plots, roofs in the owner's colour](data:image/svg+xml;base64," +
		base64.StdEncoding.EncodeToString([]byte(boardSVG())) + ")"
}
