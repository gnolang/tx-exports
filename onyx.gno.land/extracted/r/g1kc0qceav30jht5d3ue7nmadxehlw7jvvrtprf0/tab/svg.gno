package tab

import (
	"encoding/base64"
	"math"
	"strconv"
	"strings"

	"gno.land/p/g1kc0qceav30jht5d3ue7nmadxehlw7jvvrtprf0/settle"
)

// The settle-up diagram: everyone around a table, an arrow for each payment
// in the plan. Drawn as an SVG data image, which gnoweb renders inline.

const (
	svgW     = 640.0
	svgH     = 320.0
	nodeR    = 24.0
	maxNodes = 12

	colInk    = "#3b2f2f"
	colPaper  = "#f7f1e3"
	colOwed   = "#2f7d4f"
	colOwes   = "#b8562b"
	colSquare = "#a39e93"
)

type point struct{ x, y float64 }

func (t *Tab) diagram(plan []settle.Transfer) string {
	// Big tabs: only draw the people who still have money moving.
	people := t.members
	if len(people) > maxNodes {
		people = nil
		for _, m := range t.members {
			if t.netOf(m) != 0 {
				people = append(people, m)
			}
		}
		if len(people) > maxNodes {
			people = people[:maxNodes]
		}
	}

	// Seats around an oval table, first seat at the top. Two people sit at
	// the ends instead, where the arrow has room and misses the name labels.
	pos := map[string]point{}
	cx, cy := svgW/2, svgH/2-4
	rx, ry := svgW/2-110, svgH/2-62
	start := -math.Pi / 2
	if len(people) == 2 {
		start = math.Pi
	}
	for i, m := range people {
		a := start + 2*math.Pi*float64(i)/float64(len(people))
		pos[m.String()] = point{cx + rx*math.Cos(a), cy + ry*math.Sin(a)}
	}

	var s strings.Builder
	s.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="640" height="320" viewBox="0 0 640 320" font-family="Georgia, 'Times New Roman', serif">`)
	s.WriteString(`<defs><marker id="h" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse"><path d="M0 0L10 5L0 10z" fill="` + colInk + `"/></marker></defs>`)
	s.WriteString(`<rect width="640" height="320" rx="14" fill="` + colPaper + `"/>`)
	// The table itself.
	s.WriteString(`<ellipse cx="` + f(cx) + `" cy="` + f(cy) + `" rx="` + f(rx-48) + `" ry="` + f(ry-30) + `" fill="#e9dcc0" stroke="#d4c19a" stroke-width="2"/>`)

	// Seats and their name labels take up space the amount tags must avoid.
	// Names go above seats in the top half of the table, below the rest, so
	// they sit on the outside, away from incoming arrows.
	var taken []box
	above := func(p point) bool { return p.y < cy-1 }
	for _, m := range people {
		p := pos[m.String()]
		taken = append(taken, box{p.x - nodeR, p.y - nodeR, p.x + nodeR, p.y + nodeR})
		if above(p) {
			taken = append(taken, box{p.x - 40, p.y - nodeR - 34, p.x + 40, p.y - nodeR})
		} else {
			taken = append(taken, box{p.x - 40, p.y + nodeR, p.x + 40, p.y + nodeR + 34})
		}
	}

	// Lines first, then all the amount tags, then the seats on top.
	var tags strings.Builder
	for _, tr := range plan {
		p, ok1 := pos[tr.From]
		q, ok2 := pos[tr.To]
		if !ok1 || !ok2 {
			continue
		}
		line, tag := arrow(p, q, point{cx, cy}, t.fmt(tr.Amount), &taken)
		s.WriteString(line)
		tags.WriteString(tag)
	}
	s.WriteString(tags.String())

	for _, m := range people {
		p := pos[m.String()]
		n := t.netOf(m)
		fill := colSquare
		if n > 0 {
			fill = colOwed
		} else if n < 0 {
			fill = colOwes
		}
		s.WriteString(`<circle cx="` + f(p.x) + `" cy="` + f(p.y) + `" r="` + f(nodeR) + `" fill="` + fill + `" stroke="` + colPaper + `" stroke-width="3"/>`)
		s.WriteString(`<text x="` + f(p.x) + `" y="` + f(p.y+5) + `" text-anchor="middle" font-size="15" fill="#fff" font-weight="bold">` + xmlEsc(initial(t.who(m))) + `</text>`)
		label := "square"
		if n > 0 {
			label = "+" + t.fmt(n)
		} else if n < 0 {
			label = "−" + t.fmt(-n)
		}
		nameY, balY := p.y+nodeR+16, p.y+nodeR+31
		if above(p) {
			nameY, balY = p.y-nodeR-22, p.y-nodeR-8
		}
		s.WriteString(`<text x="` + f(p.x) + `" y="` + f(nameY) + `" text-anchor="middle" font-size="13" fill="` + colInk + `">` + xmlEsc(t.who(m)) + `</text>`)
		s.WriteString(`<text x="` + f(p.x) + `" y="` + f(balY) + `" text-anchor="middle" font-size="12" fill="` + fill + `">` + xmlEsc(label) + `</text>`)
	}

	// Legend.
	s.WriteString(`<text x="18" y="302" font-size="11" fill="` + colInk + `" opacity="0.7">`)
	s.WriteString(`<tspan fill="` + colOwed + `">●</tspan> is owed  <tspan fill="` + colOwes + `">●</tspan> owes  → who pays whom</text>`)
	s.WriteString(`</svg>`)

	return "![Who pays whom](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(s.String())) + ")"
}

type box struct{ x0, y0, x1, y1 float64 }

func (a box) overlaps(b box) bool {
	return a.x0 < b.x1 && b.x0 < a.x1 && a.y0 < b.y1 && b.y0 < a.y1
}

// arrow draws a gently curved line from p to q, plus a tag with the amount.
// The line bows towards the middle of the table: bowed outward, a chord
// between two seats would run through the seats beside them.
//
// The tag goes at the middle of the curve if that spot is free, otherwise it
// slides along the curve until it clears every seat, name and earlier tag.
// Arrows through the centre of a busy table would stack their tags otherwise.
func arrow(p, q, centre point, label string, taken *[]box) (line, tag string) {
	dx, dy := q.x-p.x, q.y-p.y
	d := math.Sqrt(dx*dx + dy*dy)
	if d < 1 {
		return "", ""
	}
	nx, ny := -dy/d, dx/d // unit normal
	bend := 0.18 * d
	mx, my := (p.x+q.x)/2, (p.y+q.y)/2
	if (centre.x-mx)*nx+(centre.y-my)*ny < 0 {
		nx, ny = -nx, -ny
	}
	c := point{mx + nx*bend, my + ny*bend}

	// Start and end at the edge of each seat, aiming at the control point.
	start := towards(p, c, nodeR+3)
	end := towards(q, c, nodeR+5)
	line = `<path d="M` + f(start.x) + ` ` + f(start.y) + ` Q` + f(c.x) + ` ` + f(c.y) + ` ` + f(end.x) + ` ` + f(end.y) + `" fill="none" stroke="` + colInk + `" stroke-width="1.8" marker-end="url(#h)"/>`

	w := 10 + 7.2*float64(len([]rune(label)))
	var at point
	var b box
	for i, tt := range []float64{0.5, 0.38, 0.62, 0.28, 0.72, 0.2, 0.8} {
		u := 1 - tt
		at = point{u*u*start.x + 2*u*tt*c.x + tt*tt*end.x, u*u*start.y + 2*u*tt*c.y + tt*tt*end.y}
		b = box{at.x - w/2 - 2, at.y - 12, at.x + w/2 + 2, at.y + 12}
		free := true
		for _, o := range *taken {
			if b.overlaps(o) {
				free = false
				break
			}
		}
		if free || i == 6 {
			break // last resort: accept the overlap rather than drop the amount
		}
	}
	*taken = append(*taken, b)

	tag = `<rect x="` + f(at.x-w/2) + `" y="` + f(at.y-10) + `" width="` + f(w) + `" height="20" rx="10" fill="#fffaf0" stroke="` + colInk + `" stroke-width="1"/>` +
		`<text x="` + f(at.x) + `" y="` + f(at.y+4) + `" text-anchor="middle" font-size="12" fill="` + colInk + `">` + xmlEsc(label) + `</text>`
	return line, tag
}

func towards(from, to point, dist float64) point {
	dx, dy := to.x-from.x, to.y-from.y
	d := math.Sqrt(dx*dx + dy*dy)
	if d == 0 {
		return from
	}
	return point{from.x + dx/d*dist, from.y + dy/d*dist}
}

func initial(name string) string {
	if strings.HasPrefix(name, "g1") {
		return "g"
	}
	for _, r := range name {
		return strings.ToUpper(string(r))
	}
	return "?"
}

func f(v float64) string { return strconv.FormatFloat(v, 'f', 1, 64) }

func xmlEsc(s string) string {
	return strings.NewReplacer("&", "&amp;", "<", "&lt;", ">", "&gt;", `"`, "&quot;").Replace(s)
}
