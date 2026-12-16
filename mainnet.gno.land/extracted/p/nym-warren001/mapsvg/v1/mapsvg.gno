// Package mapsvg draws the Warren world map and players' journey cards as
// self-contained SVG, in the palette and pixel style of the room scenes.
//
// Rooms are tiles on a grid of 56-unit cells. Rooms in neighbouring cells
// are joined by boardwalk corridors, rooms further apart by crystal portal
// threads. Output is deterministic, all text is escaped, and no input —
// empty, duplicated, dangling or absurd — makes it panic. The package holds
// no state.
package mapsvg

// Node is a room on the map.
type Node struct {
	Slug, Title string
	X, Y        int  // grid coordinates, may be negative
	Count       int  // active players present
	Listed      bool // unlisted rooms are dimmed
	Here        bool // highlight
}

// Edge joins two rooms by slug.
type Edge struct{ From, To string }

const (
	Cell     = 56   // grid cell, in SVG user units
	MaxNodes = 200  // rooms drawn; the rest of the world is cropped
	MaxTrail = 32   // trail steps drawn by Journey
	MaxCoord = 4096 // rooms further out than this on either axis are skipped
	MaxSize  = 800  // longest side of the image as displayed, in pixels
)

// Map returns the world map as raw SVG: every room a tile titled with its
// name, corridors between rooms in neighbouring cells, portal threads for
// any other edge. Players present show as crystal pips, the Here room wears
// a gold ring, unlisted rooms are veiled. Edges naming unknown rooms are
// ignored.
func Map(nodes []Node, edges []Edge) string {
	p := newPlan(nodes)
	if len(p.tiles) == 0 {
		return empty(0) + `</svg>`
	}
	under, over, portal := p.halls(edges)
	return header(p.w, p.h) + defs + backdrop + under + p.rooms(nil, -1, portal) + over +
		`<g transform="translate(` + num(p.w-28) + " " + num(p.h-26) + `)">` + compass + `</g></svg>`
}

// Journey returns a journey card as raw SVG: the map veiled, the rooms of
// the trail lit, the trail traced in lantern gold, a lantern that walks it
// on a loop, and title as a caption. Only the last MaxTrail steps count;
// steps naming unknown rooms are skipped, and an empty step lifts the pen:
// the player did not walk from the room before it to the room after it
// (they went home), so no line joins the two and the lantern leaps.
func Journey(nodes []Node, trail []string, title string) string {
	p := newPlan(nodes)
	if len(p.tiles) == 0 {
		return empty(captionH) + caption(3*Cell, 3*Cell, title, 0) + `</svg>`
	}
	if len(trail) > MaxTrail {
		trail = trail[len(trail)-MaxTrail:]
	}
	var steps []int
	var leaps []bool // leaps[k]: steps[k] was reached by a lift, not a walk
	lit := make([]bool, len(p.tiles))
	rooms := 0
	leap := false
	for _, slug := range trail {
		if slug == "" {
			leap = len(steps) > 0
			continue
		}
		i, ok := p.bySlug[slug]
		if !ok {
			continue
		}
		if len(steps) > 0 && steps[len(steps)-1] == i {
			leap = false // back where the pen was lifted: nothing to draw
			continue
		}
		steps = append(steps, i)
		leaps = append(leaps, leap)
		leap = false
		if !lit[i] {
			lit[i] = true
			rooms++
		}
	}
	end := -1
	if len(steps) > 0 {
		end = steps[len(steps)-1]
	}
	return header(p.w, p.h+captionH) + defs + backdrop +
		p.trail(steps, leaps) + p.rooms(lit, end, nil) + p.lantern(steps, leaps) +
		caption(p.w, p.h, title, rooms) + `</svg>`
}

// header opens the SVG for a w×h canvas, displayed at twice that size or
// scaled down to fit MaxSize.
func header(w, h int) string {
	dw, dh, long := 2*w, 2*h, w
	if h > long {
		long = h
	}
	if 2*long > MaxSize {
		dw, dh = w*MaxSize/long, h*MaxSize/long
	}
	return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ` + num(w) + " " + num(h) +
		`" width="` + num(dw) + `" height="` + num(dh) +
		`" font-family="ui-monospace,Menlo,Consolas,monospace" font-weight="bold" text-anchor="middle">`
}

// empty draws a world with no rooms yet; extra leaves room for a caption.
func empty(extra int) string {
	return header(3*Cell, 3*Cell+extra) + defs + backdrop +
		`<text x="84" y="87" font-size="9" fill="` + cLightStone + `">no rooms yet</text>`
}

// halls draws the edges, each pair of rooms once whatever its direction:
// corridors between neighbouring cells (drawn under the tiles) and portal
// threads for the rest (drawn over them, from one roof's portal mark to
// the other's). It reports which rooms a portal touches.
func (p *plan) halls(edges []Edge) (under, over string, portal []bool) {
	seen := make(map[int]bool)
	halls, hallsChunk, arcs, arcsChunk := "", "", "", ""
	for i := range edges {
		a, ok := p.bySlug[edges[i].From]
		if !ok {
			continue
		}
		b, ok := p.bySlug[edges[i].To]
		if !ok || a == b {
			continue
		}
		if a > b {
			a, b = b, a
		}
		if seen[a*MaxNodes+b] {
			continue
		}
		seen[a*MaxNodes+b] = true
		ta, tb := &p.tiles[a], &p.tiles[b]
		dx, dy := tb.cx-ta.cx, tb.cy-ta.cy
		if dx >= -Cell && dx <= Cell && dy >= -Cell && dy <= Cell {
			if hallsChunk += "M" + ta.at + "L" + tb.at; len(hallsChunk) >= chunkLen {
				halls += hallsChunk
				hallsChunk = ""
			}
			continue
		}
		if portal == nil {
			portal = make([]bool, len(p.tiles))
		}
		portal[a], portal[b] = true, true
		// Bow the thread by a fifth of its length, upwards (leftwards
		// when it runs straight up or down), like a leap over the map.
		bx, by := dy/5, -dx/5
		if dx < 0 || dx == 0 && dy > 0 {
			bx, by = -bx, -by
		}
		arcsChunk += "M" + num(ta.cx+eyeX) + " " + num(ta.cy+eyeY) +
			"q" + num(dx/2+bx) + " " + num(dy/2+by) + " " + num(dx) + " " + num(dy)
		if len(arcsChunk) >= chunkLen {
			arcs += arcsChunk
			arcsChunk = ""
		}
	}
	if halls += hallsChunk; halls != "" {
		under = `<path d="` + halls + hallCut + `<path d="` + halls + hallFloor + `<path d="` + halls + hallPlanks
	}
	if arcs += arcsChunk; arcs != "" {
		over = `<path d="` + arcs + portalGlow + `<path d="` + arcs + portalLine
	}
	return under, over, portal
}

// rooms draws every tile. On the map (lit == nil) a tile shows its players
// and portal mark, unlisted rooms are veiled and Here rooms ringed. On a
// journey card the rooms not lit are veiled and end is ringed.
func (p *plan) rooms(lit []bool, end int, portal []bool) string {
	out, chunk := `<g fill="`+cInk+`">`, ""
	for i := range p.tiles {
		t := &p.tiles[i]
		s := `<g transform="translate(` + t.at + `)">`
		if i == end || lit == nil && t.Here {
			s += `<use href="#h"/>`
		}
		roof := cStone
		if t.Listed || lit != nil {
			roof = accent(t.X, t.Y)
		}
		s += `<use href="#t" color="` + roof + `"/>`
		top, bottom, f := label(t.Title, t.Slug)
		if bottom == "" {
			s += `<text y="` + f.one + `" font-size="` + f.size + `">` + top + `</text>`
		} else {
			s += `<text y="` + f.top + `" font-size="` + f.size + `">` + top + `</text>` +
				`<text y="` + f.bottom + `" font-size="` + f.size + `">` + bottom + `</text>`
		}
		switch {
		case lit != nil:
			if !lit[i] {
				s += `<use href="#v" opacity=".6"/>`
			}
		case !t.Listed:
			s += `<use href="#v" opacity=".5"/>`
		}
		if lit == nil {
			// Over the veil: who is in a room and where its portals
			// attach stay visible even when it is unlisted.
			s += pips(t.Count)
			if portal != nil && portal[i] {
				s += `<use href="#o"/>`
			}
		}
		if chunk += s + `</g>`; len(chunk) >= chunkLen {
			out += chunk
			chunk = ""
		}
	}
	return out + chunk + `</g>`
}

// chunkLen is when a loop moves its chunk of output onto the result.
// Appending every piece straight onto a long result would copy all of it
// each time, and the GnoVM charges for copying; gathering pieces into a
// short chunk first keeps the cost linear in the size of the map.
const chunkLen = 2048

// pips shows how many players are in a room: up to three pips, or one pip
// and the number.
func pips(n int) string {
	switch {
	case n <= 0:
		return ""
	case n == 1:
		return pip1
	case n == 2:
		return pip2
	case n == 3:
		return pip3
	case n > 999:
		n = 999
	}
	return pip1 + `<text x="15" y="-17" font-size="7" text-anchor="end" fill="` + cWarm + `">` + num(n) + `</text>`
}

// captionH is the height of the journey caption band.
const captionH = 36

// trail traces the steps in gold under the tiles, so titles stay legible
// and the trail reads as lit corridors; a leap starts a new stretch.
func (p *plan) trail(steps []int, leaps []bool) string {
	if len(steps) < 2 {
		return ""
	}
	d, lines := "M"+p.tiles[steps[0]].at, 0
	for k, i := range steps[1:] {
		if leaps[k+1] {
			d += "M" + p.tiles[i].at
			continue
		}
		d += "L" + p.tiles[i].at
		lines++
	}
	if lines == 0 {
		return ""
	}
	return `<path d="` + d + `" fill="none" stroke="` + cGold + `" stroke-width="12" stroke-linejoin="round" stroke-linecap="round" opacity=".25"/>` +
		`<path d="` + d + `" fill="none" stroke="` + cGold + `" stroke-width="4" stroke-linejoin="round" stroke-linecap="round"/>`
}

// Lantern timing, in milliseconds: it walks a cell in walkMs, pauses in
// each room along the way, and waits at either end.
const (
	walkMs  = 520
	pauseMs = 280
	startMs = 500
	restMs  = 1600
)

// lantern draws the lantern that walks the trail. It hangs in the last
// room and animates relative to it, so a renderer without SMIL still shows
// it where the player is now. At a leap it vanishes from one room and
// appears in the next: the leg has no length, so takes no time.
func (p *plan) lantern(steps []int, leaps []bool) string {
	if len(steps) == 0 {
		return ""
	}
	last := &p.tiles[steps[len(steps)-1]]
	s := `<g transform="translate(` + last.at + `)"><use href="#l"/>`
	if len(steps) == 1 {
		return s + `</g>`
	}

	// The motion path, then keyPoints (the fraction of the path walked)
	// against keyTimes (the fraction of the loop elapsed), holding still
	// for a moment in every room.
	n := len(steps)
	lens := make([]float64, n)
	total := 0.0
	for k := 1; k < n; k++ {
		if leaps[k] {
			continue
		}
		a, b := &p.tiles[steps[k-1]], &p.tiles[steps[k]]
		lens[k] = hypot(b.cx-a.cx, b.cy-a.cy)
		total += lens[k]
	}
	if total == 0 {
		return s + `</g>` // nothing walked: only leaps
	}
	loop := float64(startMs+restMs+(n-2)*pauseMs) + total*walkMs/Cell

	path, points, times := "", "0", "0"
	walked, at := 0.0, float64(startMs)
	for k, i := range steps {
		t := &p.tiles[i]
		step := num(t.cx-last.cx) + " " + num(t.cy-last.cy)
		if k == 0 {
			path = "M" + step
			points += ";0"
			times += ";" + frac(int(at*1000/loop))
			continue
		}
		if leaps[k] {
			path += "M" + step
		} else {
			path += "L" + step
		}
		walked += lens[k]
		at += lens[k] * walkMs / Cell
		pt := frac(int(walked*1000/total + 0.5))
		points += ";" + pt
		times += ";" + frac(int(at*1000/loop))
		if k < n-1 {
			at += pauseMs
			points += ";" + pt
			times += ";" + frac(int(at*1000/loop))
		}
	}
	return s + `<animateMotion dur="` + tenths(int(loop/100+0.5)) + `s" repeatCount="indefinite" calcMode="linear" path="` +
		path + `" keyPoints="` + points + `;1" keyTimes="` + times + `;1"/></g>`
}

// hypot returns the length of (dx, dy). math.Sqrt runs as interpreted
// software floating point at ~160k gas a call; two Newton steps from the
// estimate max + min/2 (at most 12% high) land within a relative 2e-5 of
// the root.
func hypot(dx, dy int) float64 {
	if dx < 0 {
		dx = -dx
	}
	if dy < 0 {
		dy = -dy
	}
	if dx < dy {
		dx, dy = dy, dx
	}
	if dy == 0 {
		return float64(dx)
	}
	v := float64(dx*dx + dy*dy)
	x := float64(dx) + float64(dy)/2
	x = (x + v/x) / 2
	return (x + v/x) / 2
}

// caption writes the card's title under a w×h map, with the number of
// rooms visited.
func caption(w, h int, title string, rooms int) string {
	n := "1 room"
	if rooms != 1 {
		n = num(rooms) + " rooms"
	}
	// The title gets the width the count leaves: margins of 14 and a gap
	// of 8 around a 9-unit count (5.4 a character), at 6.6 a column.
	fit := (10*(w-36) - 54*len(n)) / 66
	if fit < 4 {
		fit = 4
	}
	y := num(h + 23)
	return `<rect y="` + num(h) + `" width="100%" height="` + num(captionH) + `" fill="` + cShadow + `"/>` +
		`<rect y="` + num(h) + `" width="100%" height="1" fill="` + cGold + `" opacity=".6"/>` +
		`<text x="14" y="` + y + `" font-size="11" text-anchor="start" fill="` + cParchment + `">` + text(title, fit) + `</text>` +
		`<text x="` + num(w-14) + `" y="` + y + `" font-size="9" text-anchor="end" fill="` + cGold + `">` + n + `</text>`
}
