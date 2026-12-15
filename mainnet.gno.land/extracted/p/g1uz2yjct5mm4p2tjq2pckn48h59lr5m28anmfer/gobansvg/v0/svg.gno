// Package gobansvg draws a Go board as an SVG image that gnoweb can show.
// It depends only on a three-method view of a board, so any Go engine fits.
package gobansvg

import (
	"encoding/base64"
	"strconv"
	"strings"
)

// Board is the read-only view the renderer needs: 0 empty, 1 black, 2 white.
type Board interface {
	Size() int
	At(x, y int) uint8
}

// Options select the marks drawn on top of the stones.
type Options struct {
	Pixels    int      // width and height of the image; 0 means 360
	Last      [2]int   // last move, {-1, -1} for none
	Dead      [][2]int // stones drawn faded with a cross (scoring phase)
	Owner     []uint8  // per point (y*size+x): territory owner 1 or 2, 0 none; nil to skip
	Highlight [][2]int // puzzle target stones, drawn with a red ring
}

const columns = "ABCDEFGHJKLMNOPQRST"

// SVG renders the board. Coordinates: (0, 0) is the top-left point.
func SVG(b Board, o Options) string {
	n := b.Size()
	if o.Pixels <= 0 {
		o.Pixels = 360
	}
	cell := o.Pixels * 5 / (5*n + 7) // margin of 1.2 cells: labels sit outside the edge stones
	m := cell * 6 / 5
	end := m + (n-1)*cell
	pos := func(i int) string { return strconv.Itoa(m + i*cell) }
	px := strconv.Itoa(o.Pixels)
	r := cell * 47 / 100

	var s strings.Builder
	s.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="` + px + `" height="` + px + `" viewBox="0 0 ` + px + ` ` + px + `">`)
	s.WriteString(`<rect width="` + px + `" height="` + px + `" rx="6" fill="#dcb35c"/>`)
	s.WriteString(`<g stroke="#3b2a12" stroke-width="1">`)
	for i := 0; i < n; i++ {
		s.WriteString(`<line x1="` + pos(0) + `" y1="` + pos(i) + `" x2="` + strconv.Itoa(end) + `" y2="` + pos(i) + `"/>`)
		s.WriteString(`<line x1="` + pos(i) + `" y1="` + pos(0) + `" x2="` + pos(i) + `" y2="` + strconv.Itoa(end) + `"/>`)
	}
	s.WriteString(`</g>`)
	for _, h := range stars(n) {
		s.WriteString(`<circle class="star" cx="` + pos(h[0]) + `" cy="` + pos(h[1]) + `" r="` + strconv.Itoa(cell/9+1) + `" fill="#3b2a12"/>`)
	}
	f := cell * 2 / 5
	bottom := strconv.Itoa((end+r+o.Pixels)/2 + f/3) // centred in the band below the edge stones
	left := strconv.Itoa((m - r) / 2)
	s.WriteString(`<g font-family="sans-serif" font-size="` + strconv.Itoa(f) + `" fill="#3b2a12" text-anchor="middle">`)
	for i := 0; i < n; i++ {
		s.WriteString(`<text x="` + pos(i) + `" y="` + bottom + `">` + string(columns[i]) + `</text>`)
		s.WriteString(`<text x="` + left + `" y="` + strconv.Itoa(m+i*cell+f/3) + `">` + strconv.Itoa(n-i) + `</text>`)
	}
	s.WriteString(`</g>`)

	dead := map[int]bool{}
	for _, d := range o.Dead {
		dead[d[1]*n+d[0]] = true
	}
	for y := 0; y < n; y++ {
		for x := 0; x < n; x++ {
			c := b.At(x, y)
			if c != 1 && c != 2 {
				continue
			}
			fill, stroke := `#111`, `#000`
			if c == 2 {
				fill, stroke = `#f5f3ea`, `#555`
			}
			op := ""
			if dead[y*n+x] {
				op = ` opacity="0.45"`
			}
			s.WriteString(`<circle class="stone" cx="` + pos(x) + `" cy="` + pos(y) + `" r="` + strconv.Itoa(r) + `" fill="` + fill + `" stroke="` + stroke + `"` + op + `/>`)
		}
	}
	if o.Owner != nil {
		q := cell * 3 / 10
		for i, w := range o.Owner {
			if (w != 1 && w != 2) || i >= n*n || (b.At(i%n, i/n) != 0 && !dead[i]) {
				continue
			}
			fill := `#111`
			if w == 2 {
				fill = `#f5f3ea`
			}
			s.WriteString(`<rect class="terr" x="` + strconv.Itoa(m+(i%n)*cell-q/2) + `" y="` + strconv.Itoa(m+(i/n)*cell-q/2) + `" width="` + strconv.Itoa(q) + `" height="` + strconv.Itoa(q) + `" fill="` + fill + `" stroke="#555" stroke-width="0.5"/>`)
		}
	}
	for _, d := range o.Dead {
		x, y, k := m+d[0]*cell, m+d[1]*cell, r/2
		s.WriteString(`<path class="dead" d="M` + strconv.Itoa(x-k) + ` ` + strconv.Itoa(y-k) + `L` + strconv.Itoa(x+k) + ` ` + strconv.Itoa(y+k) + `M` + strconv.Itoa(x+k) + ` ` + strconv.Itoa(y-k) + `L` + strconv.Itoa(x-k) + ` ` + strconv.Itoa(y+k) + `" stroke="#c0392b" stroke-width="2"/>`)
	}
	for _, h := range o.Highlight {
		s.WriteString(`<circle class="target" cx="` + pos(h[0]) + `" cy="` + pos(h[1]) + `" r="` + strconv.Itoa(r+2) + `" fill="none" stroke="#c0392b" stroke-width="3"/>`)
	}
	if lx, ly := o.Last[0], o.Last[1]; lx >= 0 && ly >= 0 && lx < n && ly < n && b.At(lx, ly) != 0 {
		mark := `#f5f3ea`
		if b.At(lx, ly) == 2 {
			mark = `#111`
		}
		s.WriteString(`<circle class="last" cx="` + pos(lx) + `" cy="` + pos(ly) + `" r="` + strconv.Itoa(r/2) + `" fill="none" stroke="` + mark + `" stroke-width="2"/>`)
	}
	s.WriteString(`</svg>`)
	return s.String()
}

// DataURL wraps an SVG for a markdown image. Base64 matters: a raw SVG holds
// spaces, which end a markdown link destination, so gnoweb would show text.
func DataURL(svg string) string {
	return "data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg))
}

// stars returns the star points (hoshi) of the usual board sizes.
func stars(n int) [][2]int {
	var at []int
	switch n {
	case 9:
		return [][2]int{{2, 2}, {6, 2}, {4, 4}, {2, 6}, {6, 6}}
	case 13:
		at = []int{3, 6, 9}
	case 19:
		at = []int{3, 9, 15}
	default:
		return nil
	}
	out := [][2]int{}
	for _, y := range at {
		for _, x := range at {
			out = append(out, [2]int{x, y})
		}
	}
	return out
}
