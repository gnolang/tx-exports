// Package pixel turns pixel-art sprites into SVG and data URIs, so a realm
// can show images on gnoweb without an external image host.
//
// A sprite is a slice of strings, one character per pixel. Characters that are
// not in the Palette are transparent. Example:
//
//	hero := pixel.Sprite{".rr.", "rkkr", ".rr."}
//	pal := pixel.Palette{'r': "#b13e53", 'k': "#1a1c2c"}
//	md := pixel.Image("hero", hero, pal, 8) // "![hero](data:image/svg+xml;base64,...)"
package pixel

import (
	"encoding/base64"
	"strconv"
	"strings"
)

// Sprite is a list of pixel rows; every row must have the same length.
type Sprite []string

// Palette maps a character to a CSS color (e.g. "#1a1c2c").
type Palette map[byte]string

const dataURIPrefix = "data:image/svg+xml;base64,"

// Size returns the sprite width and height. It panics if the sprite is empty
// or its rows have different lengths.
func (s Sprite) Size() (w, h int) {
	if len(s) == 0 || len(s[0]) == 0 {
		panic("empty sprite")
	}
	w = len(s[0])
	for _, row := range s {
		if len(row) != w {
			panic("ragged sprite")
		}
	}
	return w, len(s)
}

// SVG draws the sprite as an <svg>. Neighbouring pixels of the same color in a
// row are merged into one <rect> (run-length), which keeps the SVG small and
// cheap to render. scale is the displayed size of one pixel, in px.
func SVG(s Sprite, p Palette, scale int) string {
	if scale < 1 {
		panic("scale must be >= 1")
	}
	w, h := s.Size()
	var sb strings.Builder
	sb.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="`)
	sb.WriteString(strconv.Itoa(w * scale))
	sb.WriteString(`" height="`)
	sb.WriteString(strconv.Itoa(h * scale))
	sb.WriteString(`" viewBox="0 0 `)
	sb.WriteString(strconv.Itoa(w) + " " + strconv.Itoa(h))
	sb.WriteString(`" shape-rendering="crispEdges">`)
	for y, row := range s {
		for x := 0; x < w; {
			c := row[x]
			run := 1
			for x+run < w && row[x+run] == c {
				run++
			}
			if color, ok := p[c]; ok {
				sb.WriteString(`<rect x="` + strconv.Itoa(x) + `" y="` + strconv.Itoa(y) +
					`" width="` + strconv.Itoa(run) + `" height="1" fill="` + color + `"/>`)
			}
			x += run
		}
	}
	sb.WriteString(`</svg>`)
	return sb.String()
}

// DataURI wraps an SVG in a base64 data URI (allowed by the gnoweb CSP).
func DataURI(svg string) string {
	return dataURIPrefix + base64.StdEncoding.EncodeToString([]byte(svg))
}

// Image returns a Markdown image ready to use in Render().
// alt must be safe text (never raw user input).
func Image(alt string, s Sprite, p Palette, scale int) string {
	return "![" + alt + "](" + DataURI(SVG(s, p, scale)) + ")"
}
