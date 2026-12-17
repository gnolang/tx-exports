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

// Draw draws a shape as an SVG: hooks along the top, things on ropes below,
// and the places that keep things (a ledger, a pocket, a key ring) beside the
// hooks. Ropes in `cut` are drawn dashed. A thing not in `reached` is drawn
// faded. Two things that hold each other are drawn as two curves. Once a rope
// has been cut (cut is not zero) dotted lines run from each place to the things
// it keeps; before that the places are drawn alone.
func Draw(s Shape, cut uint64, reached []bool) string {
	xs, ys, px, h := layoutAll(s)
	ws := wheres(s)
	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 640 ` + strconv.Itoa(h) + `" width="640" height="` + strconv.Itoa(h) + `" font-family="Georgia,serif" font-size="11">`)
	b.WriteString(`<rect width="640" height="` + strconv.Itoa(h) + `" fill="#1b1410"/>`)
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
	var placed []spot
	free := func(p spot) bool {
		for _, q := range placed {
			dx, dy := p.x-q.x, p.y-q.y
			if dx < 0 {
				dx = -dx
			}
			if dy < 0 {
				dy = -dy
			}
			if dx < 22 && dy < 15 {
				return false
			}
		}
		for i := range s.Things {
			dx, dy := p.x-xs[i], p.y-ys[i]
			if dx < 0 {
				dx = -dx
			}
			if dy < 0 {
				dy = -dy
			}
			if dx < 20 && dy < 20 {
				return false
			}
		}
		return true
	}
	for i, rp := range s.Ropes {
		stroke := `stroke="#c9a66b" stroke-width="2"`
		if cut&(uint64(1)<<uint(i)) != 0 {
			stroke = `stroke="#a33" stroke-width="2" stroke-dasharray="4 5"`
		}
		x1, y1, x2, y2 := xs[rp.From], ys[rp.From], xs[rp.To], ys[rp.To]
		side := 0 // a rope of a loop bends to one side, its partner to the other
		if partner(s, i) >= 0 {
			side = 1
			if rp.From > rp.To {
				side = -1
			}
		}
		at := func(t int) spot { // t in per cent along the rope
			if side == 0 {
				return spot{x1 + (x2-x1)*t/100, y1 + (y2-y1)*t/100}
			}
			cx, cy := (x1+x2)/2+side*76, (y1+y2)/2 // the control point sits twice as far out as the curve does
			u := 100 - t
			return spot{(u*u*x1 + 2*u*t*cx + t*t*x2) / 10000, (u*u*y1 + 2*u*t*cy + t*t*y2) / 10000}
		}
		if side == 0 {
			b.WriteString(`<line x1="` + strconv.Itoa(x1) + `" y1="` + strconv.Itoa(y1) + `" x2="` + strconv.Itoa(x2) + `" y2="` + strconv.Itoa(y2) + `" ` + stroke + `/>`)
		} else {
			cx, cy := (x1+x2)/2+side*76, (y1+y2)/2
			b.WriteString(`<path d="M` + strconv.Itoa(x1) + ` ` + strconv.Itoa(y1) + ` Q` + strconv.Itoa(cx) + ` ` + strconv.Itoa(cy) + ` ` + strconv.Itoa(x2) + ` ` + strconv.Itoa(y2) + `" fill="none" ` + stroke + `/>`)
		}
		// the rope number goes where it covers no other number and no thing
		pos := at(50)
		for _, t := range []int{50, 40, 60, 30, 70, 25, 75} {
			if p := at(t); free(p) {
				pos = p
				break
			}
		}
		placed = append(placed, pos)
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
		// a thing in a loop has its name beside it, clear of the two curves
		inLoop := false
		for j := range s.Ropes {
			if (s.Ropes[j].From == i || s.Ropes[j].To == i) && partner(s, j) >= 0 {
				inLoop = true
			}
		}
		tx, ty, anchor := xs[i], ys[i]+30, "middle"
		if inLoop {
			tx, ty, anchor = xs[i]+48, ys[i]+4, "start"
			if xs[i]+48+len(d.Name)*6 > 636 {
				tx, anchor = xs[i]-48, "end"
			}
		}
		b.WriteString(`<text x="` + strconv.Itoa(tx) + `" y="` + strconv.Itoa(ty) + `" text-anchor="` + anchor + `" fill="#e8dcc5" stroke="#1b1410" stroke-width="4" paint-order="stroke">` + d.Name + `</text>`)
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
