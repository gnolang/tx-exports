// Package bigsvg is a Phase 1 spike: does gnoweb render a ~40 KB inline
// data:image/svg+xml image from Render?
package bigsvg

import (
	"encoding/base64"
	"strconv"
	"strings"
)

// cellar builds an SVG of roughly n bytes from rows of cask shapes.
func cellar(n int) string {
	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 800 400"><rect width="800" height="400" fill="#0c0a08"/>`)
	for i := 0; b.Len() < n; i++ {
		x := strconv.Itoa((i * 37) % 780)
		y := strconv.Itoa((i * 53) % 380)
		b.WriteString(`<circle cx="` + x + `" cy="` + y + `" r="9" fill="#c9a45a" fill-opacity="0.35" stroke="#5a3e1b"/>`)
	}
	b.WriteString(`</svg>`)
	return b.String()
}

func Render(path string) string {
	size := 40_000
	if n, err := strconv.Atoi(path); err == nil && n > 0 && n <= 900_000 {
		size = n
	}
	svg := cellar(size)
	return "# Big SVG spike\n\nraw svg bytes: " + strconv.Itoa(len(svg)) + "\n\n" +
		"![cellar map](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg)) + ")\n"
}
