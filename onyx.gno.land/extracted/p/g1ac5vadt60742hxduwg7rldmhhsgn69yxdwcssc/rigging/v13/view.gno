package rigging

import (
	"encoding/base64"
	"strconv"
	"strings"
)

// JSON describes the rig as the realm sees it: every thing in the shape with
// whether the rig still reaches it and what it holds now, every rope with
// whether it is cut, and the hidden holds. The realm reads these from its own
// objects; the chain's answer about deleted objects is a separate query.
func (r *Rig) JSON(token string) string {
	s := r.Shape()
	live := r.Live(s)
	hooks := hookIndex(s)
	reached := r.Reached(s)
	// what each reached thing holds now, slot by slot, read from the live
	// objects: the id of the thing in the slot, or null when it is let go
	slotsOf := make([]int, len(s.Things))
	for _, rp := range s.Ropes {
		if rp.Slot+1 > slotsOf[rp.From] {
			slotsOf[rp.From] = rp.Slot + 1
		}
	}
	holds := func(i int) string {
		if !reached[i] {
			return "[]"
		}
		var b strings.Builder
		b.WriteString("[")
		for slot := 0; slot < slotsOf[i]; slot++ {
			if slot > 0 {
				b.WriteString(",")
			}
			var held Thing
			if hooks[i] >= 0 {
				held = *r.hookSlot(hooks[i])
			} else if live[i] != nil {
				held = live[i][slot]
			}
			id := -1
			if held != nil {
				for _, rp := range s.Ropes {
					if rp.From == i && rp.Slot == slot {
						id = rp.To
					}
				}
			}
			if id < 0 {
				b.WriteString("null")
			} else {
				b.WriteString(strconv.Itoa(id))
			}
		}
		b.WriteString("]")
		return b.String()
	}

	var b strings.Builder
	b.WriteString(`{"token":` + strconv.Quote(token))
	b.WriteString(`,"level":` + strconv.Itoa(r.Level))
	b.WriteString(`,"seed":` + strconv.FormatInt(r.Seed, 10))
	b.WriteString(`,"name":` + strconv.Quote(s.Name))
	// the rule the level shows is told only once a rope has been cut
	cuts := 0
	for i := range s.Ropes {
		if r.IsCut(i) {
			cuts++
		}
	}
	if cuts > 0 {
		b.WriteString(`,"title":` + strconv.Quote(s.Title))
		b.WriteString(`,"lesson":` + strconv.Quote(s.Lesson))
	}
	b.WriteString(`,"things":[`)
	for i, d := range s.Things {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"id":` + strconv.Itoa(i))
		b.WriteString(`,"kind":` + strconv.Quote(d.Kind))
		b.WriteString(`,"name":` + strconv.Quote(d.Name))
		b.WriteString(`,"reached":` + strconv.FormatBool(reached[i]))
		b.WriteString(`,"holds":` + holds(i))
		b.WriteString(`,"short":` + strconv.Quote(ShortName(d.Name)) + "}")
	}
	b.WriteString(`],"ropes":[`)
	for i, rp := range s.Ropes {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"rope":` + strconv.Itoa(i))
		b.WriteString(`,"from":` + strconv.Itoa(rp.From))
		b.WriteString(`,"slot":` + strconv.Itoa(rp.Slot))
		b.WriteString(`,"to":` + strconv.Itoa(rp.To))
		b.WriteString(`,"cut":` + strconv.FormatBool(r.IsCut(i)))
		// a rope can be cut only while what holds it is still reached
		b.WriteString(`,"live":` + strconv.FormatBool(!r.IsCut(i) && reached[rp.From]) + "}")
	}
	b.WriteString(`],"hidden":[`)
	// which things a place lists is told only once a rope has been cut; before
	// that the rig shows the places and nothing about what they hold
	if cuts > 0 {
		for i, h := range s.Hidden {
			if i > 0 {
				b.WriteString(",")
			}
			b.WriteString(`{"where":` + strconv.Quote(h.Where))
			b.WriteString(`,"key":` + strconv.Quote(h.Key))
			b.WriteString(`,"thing":` + strconv.Itoa(h.Thing) + "}")
		}
	} else if len(s.Hidden) > 0 {
		b.WriteString(`{"where":` + strconv.Quote(s.Hidden[0].Where) + "}")
	}
	b.WriteString("]}")
	return b.String()
}

// LevelJSON describes one level's shape without any live state.
func LevelJSON(s Shape) string {
	var b strings.Builder
	b.WriteString(`{"level":` + strconv.Itoa(s.Level))
	b.WriteString(`,"name":` + strconv.Quote(s.Name))
	b.WriteString(`,"blurb":` + strconv.Quote(s.Blurb))
	b.WriteString(`,"things":` + strconv.Itoa(len(s.Things)))
	b.WriteString(`,"ropes":` + strconv.Itoa(len(s.Ropes)))
	b.WriteString(`,"hidden":` + strconv.Itoa(len(s.Hidden)) + "}")
	return b.String()
}

// placeLabel is how a place that keeps things reads on the drawing.
func placeLabel(where string) string {
	if where == WhereRing {
		return "key ring"
	}
	return where
}

// wheres lists the places a shape keeps things in, once each, in the order the
// shape lists them.
func wheres(s Shape) []string {
	var out []string
	for _, h := range s.Hidden {
		seen := false
		for _, w := range out {
			if w == h.Where {
				seen = true
			}
		}
		if !seen {
			out = append(out, h.Where)
		}
	}
	return out
}

// Layout places each thing of a shape on a grid by its depth below the hooks.
// It returns x and y in a 640 wide drawing, and the drawing height. The places
// that keep things hang on the hook row, after the hooks.
func Layout(s Shape) (xs, ys []int, height int) {
	xs, ys, _, height = layoutAll(s)
	return xs, ys, height
}

// layoutAll also returns the x of each place, in the order of wheres.
func layoutAll(s Shape) (xs, ys, px []int, height int) {
	n := len(s.Things)
	depth := make([]int, n)
	for i := range depth {
		depth[i] = -1
	}
	var queue []int
	for i, d := range s.Things {
		if d.Kind == KindHook {
			depth[i] = 0
			queue = append(queue, i)
		}
	}
	for len(queue) > 0 {
		t := queue[0]
		queue = queue[1:]
		for _, rp := range s.Ropes {
			if rp.From == t && depth[rp.To] < 0 {
				depth[rp.To] = depth[t] + 1
				queue = append(queue, rp.To)
			}
		}
	}
	maxd := 0
	for i := range depth {
		if depth[i] < 0 {
			depth[i] = 1
		}
		if depth[i] > maxd {
			maxd = depth[i]
		}
	}
	rows := make([][]int, maxd+1)
	for i := 0; i < n; i++ {
		rows[depth[i]] = append(rows[depth[i]], i)
	}
	ws := wheres(s)
	xs = make([]int, n)
	ys = make([]int, n)
	for d, row := range rows {
		if d > 0 {
			orderByParents(s, depth, xs, row)
		}
		count := len(row)
		if d == 0 {
			count += len(ws)
		}
		for k, id := range row {
			xs[id] = (k + 1) * 640 / (count + 1)
			ys[id] = 50 + d*90
		}
		if d == 0 {
			for k := range ws {
				px = append(px, (len(row)+k+1)*640/(count+1))
			}
		}
	}
	return xs, ys, px, 100 + maxd*90
}

// orderByParents sorts one row of the drawing by the average x of the things
// above each one (ties by number), so ropes cross less. Everything it reads is
// already placed, so the result is the same on every node.
func orderByParents(s Shape, depth, xs, row []int) {
	key := make([]int, len(row))
	for k, id := range row {
		sum, cnt := 0, 0
		for _, rp := range s.Ropes {
			if rp.To == id && depth[rp.From] < depth[id] && xs[rp.From] > 0 {
				sum += xs[rp.From]
				cnt++
			}
		}
		key[k] = 320
		if cnt > 0 {
			key[k] = sum / cnt
		}
	}
	for i := 1; i < len(row); i++ {
		for j := i; j > 0 && (key[j] < key[j-1] || (key[j] == key[j-1] && row[j] < row[j-1])); j-- {
			key[j], key[j-1] = key[j-1], key[j]
			row[j], row[j-1] = row[j-1], row[j]
		}
	}
}

// partner returns the rope that runs the other way between the same two
// things, or -1.
func partner(s Shape, i int) int {
	for j, q := range s.Ropes {
		if q.From == s.Ropes[i].To && q.To == s.Ropes[i].From {
			return j
		}
	}
	return -1
}

type spot struct{ x, y int }

// shape is the path of one rope in the drawing: a straight line, or a quadratic
// curve through the control point cx, cy.
type shape struct {
	x1, y1, x2, y2, cx, cy int
	curved                 bool
}

// clearance is how far a rope must stay from the middle of a thing it does not end at:
// the thing's radius of 14 and a margin.
const clearance = 22

func isqrt(n int) int {
	if n <= 0 {
		return 0
	}
	x := n
	y := (x + 1) / 2
	for y < x {
		x = y
		y = (x + n/x) / 2
	}
	return x
}

// pointOn is the point t per cent along a rope.
func (r shape) pointOn(t int) spot {
	if !r.curved {
		return spot{r.x1 + (r.x2-r.x1)*t/100, r.y1 + (r.y2-r.y1)*t/100}
	}
	u := 100 - t
	return spot{(u*u*r.x1 + 2*u*t*r.cx + t*t*r.x2) / 10000, (u*u*r.y1 + 2*u*t*r.cy + t*t*r.y2) / 10000}
}

// nearEnd is whether a point is within a thing's own radius of either end of the rope.
func nearEnd(r shape, p spot) bool {
	a, b := p.x-r.x1, p.y-r.y1
	c, d := p.x-r.x2, p.y-r.y2
	return a*a+b*b < 24*24 || c*c+d*d < 24*24
}

// passesThing reports the nearest a rope comes to the middle of any thing that is not
// one of its two ends (as a squared distance, and 0 when it crosses the name of one),
// sampled along its whole length, and whether it leaves the drawing.
func passesThing(s Shape, xs, ys []int, h int, r shape, from, to int) (nearest int, outside bool) {
	nearest = 1 << 30
	var boxes [][4]int // the names of the other things: a rope may not cross one
	for k := range s.Things {
		l, rt, tp, bt := labelBox(s, xs, ys, k)
		boxes = append(boxes, [4]int{l - 3, rt + 3, tp - 3, bt + 3})
	}
	for t := 2; t <= 98; t += 2 {
		p := r.pointOn(t)
		if p.x < 6 || p.x > 634 || p.y < 6 || p.y > h {
			outside = true
		}
		for k := range s.Things {
			if k == from || k == to {
				continue
			}
			dx, dy := p.x-xs[k], p.y-ys[k]
			if d := dx*dx + dy*dy; d < nearest {
				nearest = d
			}
			if b := boxes[k]; p.x >= b[0] && p.x <= b[1] && p.y >= b[2] && p.y <= b[3] && !nearEnd(r, p) {
				nearest = 0
			}
		}
	}
	return nearest, outside
}

// ropeShape returns the path of rope i. A rope of a loop bends to one side and its
// partner to the other. Any other rope is a straight line unless that line would pass
// through a thing it does not end at: then it bends around it, as a curve on the side
// (and by the amount) that clears everything, the smallest bend first.
func ropeShape(s Shape, xs, ys []int, h, i int) shape {
	rp := s.Ropes[i]
	r := shape{x1: xs[rp.From], y1: ys[rp.From], x2: xs[rp.To], y2: ys[rp.To]}
	r.cx, r.cy = (r.x1+r.x2)/2, (r.y1+r.y2)/2
	if partner(s, i) >= 0 {
		side := 1
		if rp.From > rp.To {
			side = -1
		}
		r.curved = true
		best, bestNear := r, -1
		for _, k := range []int{76, 110, 150, 200} {
			c := r
			c.cx += side * k // the control point sits twice as far out as the curve does
			near, out := passesThing(s, xs, ys, h, c, rp.From, rp.To)
			if near >= clearance*clearance && !out {
				return c
			}
			if !out && near > bestNear {
				best, bestNear = c, near
			}
		}
		if bestNear < 0 {
			r.cx += side * 76
			return r
		}
		return best
	}
	if near, out := passesThing(s, xs, ys, h, r, rp.From, rp.To); near >= clearance*clearance && !out {
		return r
	}
	dx, dy := r.x2-r.x1, r.y2-r.y1
	ln := isqrt(dx*dx + dy*dy)
	if ln == 0 {
		return r
	}
	mx, my := r.cx, r.cy
	best, bestNear := r, -1
	for _, k := range []int{40, -40, 50, -50, 65, -65, 80, -80, 95, -95, 110, -110, 130, -130, 150, -150, 175, -175, 200, -200, 230, -230, 260, -260} {
		c := r
		c.curved = true
		c.cx, c.cy = mx+(-dy)*k/ln, my+dx*k/ln // k is how far out the control point sits
		near, out := passesThing(s, xs, ys, h, c, rp.From, rp.To)
		if out {
			continue
		}
		if near >= clearance*clearance {
			return c
		}
		if near > bestNear {
			best, bestNear = c, near
		}
	}
	return best
}

// thingLabel is where the name of thing i is written: below it, or beside it
// when the thing is in a loop, clear of the two curves.
func thingLabel(s Shape, xs, ys []int, i int) (x, y int, anchor string) {
	inLoop := false
	for j := range s.Ropes {
		if (s.Ropes[j].From == i || s.Ropes[j].To == i) && partner(s, j) >= 0 {
			inLoop = true
		}
	}
	x, y, anchor = xs[i], ys[i]+30, "middle"
	if inLoop {
		x, y, anchor = xs[i]+48, ys[i]+4, "start"
		if xs[i]+48+len(s.Things[i].Name)*6 > 636 {
			x, anchor = xs[i]-48, "end"
		}
	}
	return
}

// labelBox is the box a name takes, as left, right, top and bottom.
func labelBox(s Shape, xs, ys []int, i int) (l, r, t, b int) {
	x, y, anchor := thingLabel(s, xs, ys, i)
	w := len(s.Things[i].Name)*6 + 4
	switch anchor {
	case "middle":
		l, r = x-w/2, x+w/2
	case "start":
		l, r = x, x+w
	default:
		l, r = x-w, x
	}
	return l, r, y - 11, y + 4
}

// numberSpots picks where each rope's number goes: on the rope, where it covers
// no other number, no thing and no name. It always gives the same answer.
func numberSpots(s Shape) []spot {
	xs, ys, _, h := layoutAll(s)
	var placed []spot
	abs := func(n int) int {
		if n < 0 {
			return -n
		}
		return n
	}
	free := func(p spot) bool {
		for _, q := range placed {
			if abs(p.x-q.x) < 22 && abs(p.y-q.y) < 15 {
				return false
			}
		}
		for i := range s.Things {
			if abs(p.x-xs[i]) < 20 && abs(p.y-ys[i]) < 20 {
				return false
			}
			l, r, t, b := labelBox(s, xs, ys, i)
			if p.x+10 > l && p.x-2 < r && p.y+6 > t && p.y-6 < b {
				return false
			}
		}
		return true
	}
	for i := range s.Ropes {
		r := ropeShape(s, xs, ys, h, i)
		pos := r.pointOn(50)
		for _, t := range []int{50, 40, 60, 35, 65, 30, 70, 25, 75, 45, 55, 20, 80, 15, 85, 10, 90} {
			if p := r.pointOn(t); free(p) {
				pos = p
				break
			}
		}
		placed = append(placed, pos)
	}
	return placed
}

// Draw draws a shape as an SVG: hooks along the top, things on ropes below,
// and the places that keep things (a ledger, a pocket, a key ring) beside the
// hooks. A rope that is cut is red and dashed. A rope that a deleted thing
// held is grey and dashed (the thing is gone, and so is what it held, which is
// how Describe words it too). Every other rope is solid. A thing not in
// `reached` is drawn faded. Two things that hold each other are drawn as two
// curves. Once a rope has been cut (cut is not zero) dotted lines run from each
// place to the things it keeps, and a short key is written under the drawing;
// before that the places are drawn alone.
func Draw(s Shape, cut uint64, reached []bool) string {
	xs, ys, px, h := layoutAll(s)
	ws := wheres(s)
	stored := Stored(s, cut)
	total := h
	if cut != 0 {
		total = h + 26 // room for the key
	}
	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 640 ` + strconv.Itoa(total) + `" width="640" height="` + strconv.Itoa(total) + `" font-family="Georgia,serif" font-size="11">`)
	b.WriteString(`<rect width="640" height="` + strconv.Itoa(total) + `" fill="#1b1410"/>`)
	// the dotted lines from a place to what it keeps, told only after a cut
	if cut != 0 {
		for _, hd := range s.Hidden {
			for k, w := range ws {
				if w == hd.Where {
					b.WriteString(`<line x1="` + strconv.Itoa(px[k]) + `" y1="67" x2="` + strconv.Itoa(xs[hd.Thing]) + `" y2="` + strconv.Itoa(ys[hd.Thing]-14) + `" stroke="#d9a441" stroke-width="2" stroke-dasharray="2 5"/>`)
				}
			}
		}
	}
	spots := numberSpots(s)
	for i, rp := range s.Ropes {
		stroke := `stroke="#c9a66b" stroke-width="2"`
		switch {
		case cut&(uint64(1)<<uint(i)) != 0:
			stroke = `stroke="#a33" stroke-width="2" stroke-dasharray="4 5"`
		case !stored[rp.From]:
			stroke = `stroke="#6b5a45" stroke-width="2" stroke-dasharray="3 3"`
		}
		r := ropeShape(s, xs, ys, h, i)
		if !r.curved {
			b.WriteString(`<line x1="` + strconv.Itoa(r.x1) + `" y1="` + strconv.Itoa(r.y1) + `" x2="` + strconv.Itoa(r.x2) + `" y2="` + strconv.Itoa(r.y2) + `" ` + stroke + `/>`)
		} else {
			b.WriteString(`<path d="M` + strconv.Itoa(r.x1) + ` ` + strconv.Itoa(r.y1) + ` Q` + strconv.Itoa(r.cx) + ` ` + strconv.Itoa(r.cy) + ` ` + strconv.Itoa(r.x2) + ` ` + strconv.Itoa(r.y2) + `" fill="none" ` + stroke + `/>`)
		}
		pos := spots[i]
		b.WriteString(`<text x="` + strconv.Itoa(pos.x+4) + `" y="` + strconv.Itoa(pos.y+4) + `" text-anchor="middle" fill="#a89268" stroke="#1b1410" stroke-width="3" paint-order="stroke">` + strconv.Itoa(i) + `</text>`)
	}
	for k, w := range ws {
		b.WriteString(`<rect x="` + strconv.Itoa(px[k]-30) + `" y="33" width="60" height="34" rx="8" fill="#4a3b2a" stroke="#c9a66b" stroke-width="2"/>`)
		b.WriteString(`<text x="` + strconv.Itoa(px[k]) + `" y="55" text-anchor="middle" fill="#e8dcc5">` + placeLabel(w) + `</text>`)
	}
	for i, d := range s.Things {
		fill := `fill="#d9a441"`
		if d.Kind == KindHook {
			fill = `fill="#7a5b3a"`
		}
		if i < len(reached) && !reached[i] {
			fill = `fill="none" stroke="#6b5a45" stroke-dasharray="3 3"`
		}
		b.WriteString(`<circle cx="` + strconv.Itoa(xs[i]) + `" cy="` + strconv.Itoa(ys[i]) + `" r="14" ` + fill + `/>`)
		tx, ty, anchor := thingLabel(s, xs, ys, i)
		b.WriteString(`<text x="` + strconv.Itoa(tx) + `" y="` + strconv.Itoa(ty) + `" text-anchor="` + anchor + `" fill="#e8dcc5" stroke="#1b1410" stroke-width="4" paint-order="stroke">` + d.Name + `</text>`)
	}
	if cut != 0 {
		ky := strconv.Itoa(h + 8)
		b.WriteString(`<text x="12" y="` + ky + `" fill="#c9a66b">solid: holds</text>`)
		b.WriteString(`<text x="130" y="` + ky + `" fill="#c44">red dashed: cut</text>`)
		b.WriteString(`<text x="260" y="` + ky + `" fill="#8a7860">grey dashed: rope of a thing that is gone</text>`)
	}
	b.WriteString(`</svg>`)
	return b.String()
}

// DataURI wraps an SVG so a markdown image can show it.
func DataURI(svg string) string {
	return "data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg))
}

// Stored reports, for each thing, whether the chain still keeps it after the
// ropes in cut have been let go: hooks and anything a place lists are kept, a
// thing is kept while a rope from a kept thing holds it, and things that hold
// only each other keep each other (the chain counts holds and does not follow
// loops). It is the same sweep the chain does, worked out from the shape.
func Stored(s Shape, cut uint64) []bool {
	kept := make([]bool, len(s.Things))
	listed := make([]bool, len(s.Things))
	for _, h := range s.Hidden {
		listed[h.Thing] = true
	}
	held := make([]int, len(s.Things))
	for n, rp := range s.Ropes {
		if cut&(uint64(1)<<uint(n)) == 0 {
			held[rp.To]++
		}
	}
	for i := range kept {
		kept[i] = true
	}
	for changed := true; changed; {
		changed = false
		for i, d := range s.Things {
			if !kept[i] || d.Kind == KindHook || listed[i] || held[i] > 0 {
				continue
			}
			kept[i] = false
			changed = true
			for n, rp := range s.Ropes {
				if rp.From == i && cut&(uint64(1)<<uint(n)) == 0 {
					held[rp.To]--
				}
			}
		}
	}
	return kept
}

// Describe lists the things of a shape as markdown, with what each one holds
// and whether the rig still reaches it. A rope that is cut holds nothing, so it is
// written in the past ("held X on rope 0 until it was cut"), and so are the ropes
// of a thing the chain has already deleted.
func Describe(s Shape, cut uint64, reached []bool) string {
	var b strings.Builder
	stored := Stored(s, cut)
	for i, d := range s.Things {
		b.WriteString("- " + d.Name + " (" + d.Kind + ")")
		var holds, held, gone []string
		for _, rp := range s.Ropes {
			if rp.From == i {
				n := indexOfRope(s, rp)
				entry := s.Things[rp.To].Name + " on rope " + strconv.Itoa(n)
				switch {
				case cut&(uint64(1)<<uint(n)) != 0:
					held = append(held, entry)
				case stored[i]:
					holds = append(holds, entry)
				default:
					gone = append(gone, entry)
				}
			}
		}
		if len(holds) > 0 {
			b.WriteString(" holds " + strings.Join(holds, ", "))
		}
		lead := " held "
		if len(holds) > 0 {
			lead = "; it held "
		}
		if len(gone) > 0 {
			// a thing the chain has deleted holds nothing any more
			b.WriteString(" held " + strings.Join(gone, ", "))
			lead = "; it also held "
		}
		if len(held) > 0 {
			until := " until it was cut"
			if len(held) > 1 {
				until = " until they were cut"
			}
			b.WriteString(lead + strings.Join(held, ", ") + until)
		}
		if cut != 0 {
			for _, h := range s.Hidden {
				if h.Thing == i {
					b.WriteString("; " + placeNoun(h.Where) + " also lists it")
				}
			}
		}
		if i < len(reached) {
			if reached[i] {
				b.WriteString(". Reached.")
			} else {
				b.WriteString(". Not reached.")
			}
		}
		b.WriteString("\n")
	}
	return b.String()
}

// placeNoun names a place that lists a thing, as a phrase that starts a sentence part.
func placeNoun(where string) string {
	switch where {
	case WhereLedger:
		return "the ledger"
	case WherePocket:
		return "the gnome’s pocket"
	case WhereRing:
		return "the key ring"
	}
	return "a place on the wall"
}

func indexOfRope(s Shape, rp Rope) int {
	for i, q := range s.Ropes {
		if q == rp {
			return i
		}
	}
	return -1
}
