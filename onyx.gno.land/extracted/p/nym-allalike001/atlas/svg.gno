package atlas

import (
	"strconv"
	"strings"
)

// The size of a grid cell and of the room drawn in it.
const (
	cellW = 132
	cellH = 64
	roomW = 108
	roomH = 34
)

// SVG draws rooms as a standalone picture on its own dark ground, so it reads
// the same on a light page and a dark one. The room with ID here is lit.
//
// With reach 0 it draws the whole map. Otherwise it draws the part around
// here, that many cells each way up and down and one more to the sides, and
// lets exits run off the edge.
func SVG(rooms []Room, here, reach int) string {
	if len(rooms) == 0 {
		return ""
	}
	spots := Layout(rooms)
	all := make([]int, len(rooms))
	for i := range rooms {
		all[i] = i
	}
	x0, y0, x1, y1 := bounds(spots, all)
	if reach > 0 {
		c := spots[0]
		for i, r := range rooms {
			if r.ID == here {
				c = spots[i]
			}
		}
		x0, x1 = clamp(x0, x1, c.X, reach+1)
		y0, y1 = clamp(y0, y1, c.Y, reach)
	}
	w, h := (x1-x0+1)*cellW+24, (y1-y0+1)*cellH+24
	px := func(s Spot) (int, int) {
		return (s.X-x0)*cellW + 12 + cellW/2, (s.Y-y0)*cellH + 12 + cellH/2
	}
	seen := func(s Spot) bool { return s.X >= x0 && s.X <= x1 && s.Y >= y0 && s.Y <= y1 }
	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ` + num(w) + " " + num(h) +
		`" width="` + num(w) + `" height="` + num(h) + `" font-family="ui-monospace,Menlo,Consolas,monospace" font-size="10">` +
		`<rect width="100%" height="100%" fill="#15130f"/>`)

	index := map[int]int{}
	for i, r := range rooms {
		index[r.ID] = i
	}
	for i, r := range rooms {
		ax, ay := px(spots[i])
		for _, e := range r.Exits {
			to, ok := index[e.To]
			if !ok || to == i || (to < i && leads(rooms[to], r.ID)) {
				continue // drawn once, from the lower room
			}
			if !seen(spots[i]) && !seen(spots[to]) {
				continue
			}
			bx, by := px(spots[to])
			style := `stroke="#5c5546"`
			if e.Dir > NorthWest {
				style += ` stroke-dasharray="2 4"`
			}
			b.WriteString(`<line x1="` + num(ax) + `" y1="` + num(ay) + `" x2="` + num(bx) + `" y2="` + num(by) + `" ` + style + `/>`)
		}
	}
	for i, r := range rooms {
		if !seen(spots[i]) {
			continue
		}
		x, y := px(spots[i])
		fill, ink, edge := "#211e18", "#cfc6b2", "#4a4437"
		if r.ID == here {
			fill, ink, edge = "#f2b84b", "#15130f", "#f2b84b"
		}
		b.WriteString(`<rect x="` + num(x-roomW/2) + `" y="` + num(y-roomH/2) + `" width="` + num(roomW) + `" height="` + num(roomH) +
			`" rx="3" fill="` + fill + `" stroke="` + edge + `"/>`)
		lines := wrap(r.Name)
		ty := y + 3 - 6*(len(lines)-1)
		for _, l := range lines {
			b.WriteString(`<text x="` + num(x) + `" y="` + num(ty) + `" text-anchor="middle" fill="` + ink + `">` + escape(l) + `</text>`)
			ty += 12
		}
		if r.Marks > 0 {
			b.WriteString(`<circle cx="` + num(x+roomW/2) + `" cy="` + num(y-roomH/2) + `" r="4" fill="#e2603b"/>`)
		}
	}
	b.WriteString(`</svg>`)
	return b.String()
}

// clamp narrows lo..hi to n cells around c, keeping the window full where the
// map allows.
func clamp(lo, hi, c, n int) (int, int) {
	a, b := c-n, c+n
	if a < lo {
		a, b = lo, b+lo-a
	}
	if b > hi {
		a, b = a-(b-hi), hi
	}
	if a < lo {
		a = lo
	}
	return a, b
}

func leads(r Room, to int) bool {
	for _, e := range r.Exits {
		if e.To == to {
			return true
		}
	}
	return false
}

// wrap breaks a name into at most two lines of 17 letters.
func wrap(name string) []string {
	const most = 17
	if len(name) <= most {
		return []string{name}
	}
	cut := strings.LastIndex(name[:most+1], " ")
	if cut < 1 {
		return []string{name[:most-1] + "."}
	}
	rest := name[cut+1:]
	if len(rest) > most {
		rest = rest[:most-1] + "."
	}
	return []string{name[:cut], rest}
}

func num(n int) string { return strconv.Itoa(n) }

func escape(s string) string {
	s = strings.ReplaceAll(s, "&", "&amp;")
	s = strings.ReplaceAll(s, "<", "&lt;")
	return strings.ReplaceAll(s, ">", "&gt;")
}
