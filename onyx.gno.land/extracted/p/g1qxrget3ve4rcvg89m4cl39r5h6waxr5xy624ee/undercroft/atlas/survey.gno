package atlas

import (
	"encoding/base64"
	"strconv"
	"strings"
)

// Cell kinds drawn on the survey.
const (
	KindHouse   = 'h' // the Trapdoor and other warden rooms
	KindLiving  = 'l' // a room backed by its own realm
	KindChamber = 'c' // a text-only chamber carved by a visitor
	KindSealed  = 'x' // a room the warden sealed
)

// Cell is one excavated room as the survey needs it.
type Cell struct {
	Pos  Pos
	Kind byte
	ID   int
}

const cellPx = 30

// SurveySVG draws the excavated cells as an architect's plan: cross-hatched
// rock, inked chambers, open passages between neighbours, and an optional
// lantern marking where a player stands. The view is clipped to the dug area
// plus a margin of rock.
func SurveySVG(cells []Cell, lantern Pos, showLantern bool) string {
	minX, minY, maxX, maxY := -1, -1, 1, 1
	occupied := map[string]Cell{}
	for _, c := range cells {
		occupied[c.Pos.Key()] = c
		if c.Pos.X-1 < minX {
			minX = c.Pos.X - 1
		}
		if c.Pos.Y-1 < minY {
			minY = c.Pos.Y - 1
		}
		if c.Pos.X+1 > maxX {
			maxX = c.Pos.X + 1
		}
		if c.Pos.Y+1 > maxY {
			maxY = c.Pos.Y + 1
		}
	}
	w := (maxX - minX + 1) * cellPx
	h := (maxY - minY + 1) * cellPx
	px := func(x int) int { return (x - minX) * cellPx }
	py := func(y int) int { return (y - minY) * cellPx }

	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="` + itoa(w) + `" height="` + itoa(h) +
		`" viewBox="0 0 ` + itoa(w) + ` ` + itoa(h) + `" font-family="monospace">`)
	b.WriteString(`<defs><pattern id="r" width="6" height="6" patternUnits="userSpaceOnUse" patternTransform="rotate(45)">` +
		`<line x1="0" y1="0" x2="0" y2="6" stroke="#b9ad97" stroke-width="1"/></pattern></defs>`)
	b.WriteString(`<rect width="100%" height="100%" fill="#efe8d8"/>`)
	b.WriteString(`<rect width="100%" height="100%" fill="url(#r)"/>`)

	// passages first, so chambers are drawn on top of them
	for _, c := range cells {
		for _, d := range [2]Dir{East, South} {
			n := c.Pos.Step(d)
			if _, ok := occupied[n.Key()]; !ok {
				continue
			}
			x1, y1 := px(c.Pos.X)+cellPx/2, py(c.Pos.Y)+cellPx/2
			x2, y2 := px(n.X)+cellPx/2, py(n.Y)+cellPx/2
			b.WriteString(`<line x1="` + itoa(x1) + `" y1="` + itoa(y1) + `" x2="` + itoa(x2) + `" y2="` + itoa(y2) +
				`" stroke="#f8f4ea" stroke-width="10"/>`)
			b.WriteString(`<line x1="` + itoa(x1) + `" y1="` + itoa(y1) + `" x2="` + itoa(x2) + `" y2="` + itoa(y2) +
				`" stroke="#2b2620" stroke-width="0.6" stroke-dasharray="2 3"/>`)
		}
	}
	for _, c := range cells {
		x, y := px(c.Pos.X)+4, py(c.Pos.Y)+4
		s := cellPx - 8
		attrs := `fill="#f8f4ea" stroke="#2b2620" stroke-width="1.3"`
		switch c.Kind {
		case KindChamber:
			attrs = `fill="#f8f4ea" stroke="#2b2620" stroke-width="1" stroke-dasharray="3 2"`
		case KindSealed:
			attrs = `fill="#d8cfbd" stroke="#7a2e1f" stroke-width="1.3"`
		}
		b.WriteString(`<rect x="` + itoa(x) + `" y="` + itoa(y) + `" width="` + itoa(s) + `" height="` + itoa(s) + `" ` + attrs + `/>`)
		if c.Kind == KindHouse {
			b.WriteString(`<rect x="` + itoa(x+3) + `" y="` + itoa(y+3) + `" width="` + itoa(s-6) + `" height="` + itoa(s-6) +
				`" fill="none" stroke="#2b2620" stroke-width="0.6"/>`)
		}
		if c.Kind == KindSealed {
			b.WriteString(`<path d="M` + itoa(x) + ` ` + itoa(y) + `l` + itoa(s) + ` ` + itoa(s) + `M` + itoa(x+s) + ` ` + itoa(y) +
				`l-` + itoa(s) + ` ` + itoa(s) + `" stroke="#7a2e1f" stroke-width="1"/>`)
		}
		b.WriteString(`<text x="` + itoa(px(c.Pos.X)+cellPx/2) + `" y="` + itoa(py(c.Pos.Y)+cellPx/2+3) +
			`" font-size="8" text-anchor="middle" fill="#2b2620">` + itoa(c.ID) + `</text>`)
	}
	if showLantern {
		cx, cy := px(lantern.X)+cellPx/2, py(lantern.Y)+cellPx/2
		b.WriteString(`<circle cx="` + itoa(cx) + `" cy="` + itoa(cy) + `" r="12" fill="#e08a2c" fill-opacity="0.22"/>`)
		b.WriteString(`<circle cx="` + itoa(cx) + `" cy="` + itoa(cy) + `" r="3.5" fill="#c46a12"/>`)
	}
	b.WriteString(`</svg>`)
	return b.String()
}

// SurveyImage wraps SurveySVG as a markdown image with a base64 data URI,
// the only inline image form gnoweb accepts.
func SurveyImage(alt string, cells []Cell, lantern Pos, showLantern bool) string {
	svg := SurveySVG(cells, lantern, showLantern)
	return "![" + alt + "](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg)) + ")"
}

func itoa(n int) string { return strconv.Itoa(n) }
