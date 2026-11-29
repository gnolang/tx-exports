package hearthstitch

import (
	"encoding/base64"
	"strconv"
	"strings"
)

// The picture is built by hand, with no SVG library: one <path> per colour,
// made of horizontal runs. A full 32x32 cloth is at most a few kilobytes.
//
// Coordinates: the cloth occupies (ruler, ruler)..(ruler+32, ruler+32); the
// two-unit margin on the top and left carries the coordinate ruler.
const ruler = 2

// clothSVG returns a standalone SVG document for a cloth. px is the rendered
// width and height. markX/markY >= 0 outlines one cell (the latest stitch).
func clothSVG(rs []string, px int, markX, markY int) string {
	var b strings.Builder
	side := strconv.Itoa(Size + ruler)
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="`)
	b.WriteString(strconv.Itoa(px))
	b.WriteString(`" height="`)
	b.WriteString(strconv.Itoa(px))
	b.WriteString(`" viewBox="0 0 ` + side + ` ` + side + `" shape-rendering="crispEdges">`)
	b.WriteString(`<rect width="` + side + `" height="` + side + `" fill="#101015"/>`)
	b.WriteString(`<rect x="2" y="2" width="32" height="32" fill="` + palette[0] + `"/>`)

	// ruler labels every 4 cells
	b.WriteString(`<g fill="#9aa0a6" font-family="monospace" font-size="1.1" text-anchor="middle">`)
	for i := 0; i < Size; i += 4 {
		n := strconv.Itoa(i)
		p := strconv.Itoa(i + ruler)
		b.WriteString(`<text x="` + p + `.5" y="1.4">` + n + `</text>`)
		b.WriteString(`<text x="1" y="` + p + `.9">` + n + `</text>`)
	}
	b.WriteString(`</g>`)

	// one path per colour; colour 0 is the background rect above
	var d [PaletteSize]strings.Builder
	for y := 0; y < Size; y++ {
		row := rs[y]
		x := 0
		for x < Size {
			c := row[x]
			run := 1
			for x+run < Size && row[x+run] == c {
				run++
			}
			if c != '0' {
				w := strconv.Itoa(run)
				p := &d[hexVal(c)]
				p.WriteString("M" + strconv.Itoa(x+ruler) + " " + strconv.Itoa(y+ruler) + "h" + w + "v1h-" + w + "z")
			}
			x += run
		}
	}
	for i := 1; i < PaletteSize; i++ {
		if d[i].Len() == 0 {
			continue
		}
		b.WriteString(`<path fill="` + palette[i] + `" d="` + d[i].String() + `"/>`)
	}

	if markX >= 0 && markY >= 0 {
		b.WriteString(`<rect x="` + strconv.Itoa(markX+ruler) + `" y="` + strconv.Itoa(markY+ruler) +
			`" width="1" height="1" fill="none" stroke="#ffffff" stroke-width="0.12"/>`)
	}
	b.WriteString(`</svg>`)
	return b.String()
}

// swatchSVG is a small colour chip used in tables.
func swatchSVG(color int) string {
	return `<svg xmlns="http://www.w3.org/2000/svg" width="18" height="18" viewBox="0 0 18 18">` +
		`<rect width="18" height="18" rx="3" fill="` + palette[color] + `" stroke="#5b5f66"/></svg>`
}

// barSVG is a horizontal bar chart of the 16 colour counters.
func barSVG(counts [PaletteSize]int) string {
	max := 1
	for _, c := range counts {
		if c > max {
			max = c
		}
	}
	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="480" height="208" viewBox="0 0 480 208" font-family="monospace" font-size="10">`)
	b.WriteString(`<rect width="480" height="208" fill="#101015"/>`)
	for i, c := range counts {
		y := strconv.Itoa(4 + i*13)
		ty := strconv.Itoa(13 + i*13)
		w := c * 340 / max
		b.WriteString(`<text x="4" y="` + ty + `" fill="#9aa0a6">` + paletteNames[i] + `</text>`)
		b.WriteString(`<rect x="60" y="` + y + `" width="` + strconv.Itoa(w+1) + `" height="10" fill="` + palette[i] + `" stroke="#5b5f66" stroke-width="0.5"/>`)
		b.WriteString(`<text x="` + strconv.Itoa(w+68) + `" y="` + ty + `" fill="#f4ede0">` + strconv.Itoa(c) + `</text>`)
	}
	b.WriteString(`</svg>`)
	return b.String()
}

// img wraps an SVG document as a markdown image gnoweb will display.
func img(alt, svg string) string {
	return "![" + alt + "](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg)) + ")"
}
