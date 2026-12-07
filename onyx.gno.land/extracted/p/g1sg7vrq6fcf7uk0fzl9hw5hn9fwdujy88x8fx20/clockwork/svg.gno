package clockwork

import (
	"math"
	"strconv"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/svg/v0"
)

// Diagram palette: the light tokens of the project BRAND.lock, verbatim.
// Every fill, stroke and class in the SVG is one of these constants; nothing
// user-supplied ever reaches an attribute.
const (
	colBg        = "#FBF8F2" // bg
	colSurface   = "#FFFFFF" // surface
	colInk       = "#1C1A17" // ink
	colMuted     = "#5C5750" // muted
	colLine      = "#DDD6C8" // line
	colAccent    = "#8C8C00" // accent: ring on the current state
	colHighlight = "#C77D2A" // highlight: the last transition taken
	colWarn      = "#B26A00" // warn: ring on an instance that needs review
)

// Diagram geometry, in SVG user units.
const (
	boxW      = 136 // state box width
	boxH      = 40  // state box height
	colStep   = 220 // distance between layer columns
	rowStep   = 76  // distance between rows inside a column
	bandGap   = 56  // extra space between two wrapped bands
	maxCols   = 5   // layers per band before the layout snakes to a new band
	margin    = 28  // empty border around the drawing
	labelRune = 18  // longest state label shown in a box, in runes
	edgeRune  = 24  // longest transition label shown on an arrow, in runes
)

// node is one placed state box; x, y is its top-left corner.
type node struct {
	id       string
	label    string
	terminal bool
	layer    int
	x, y     int
}

// edge groups every transition between one ordered pair of states.
type edge struct {
	from, to string
	names    string
	last     bool
}

// RenderSVG returns the state diagram of w as a Markdown image (an SVG data
// URL, which gnoweb shows inline). Pass the zero Instance for a plain
// workflow diagram. For a real instance the current state gets the accent
// ring (warn colour while it needs review) and the last transition taken is
// drawn in copper.
func RenderSVG(w Workflow, in Instance) string {
	return diagram(w, in).Render("state diagram")
}

// RenderSVGWidth is RenderSVG drawn at the given display width (the
// drawing scales, the layout does not change). gnoweb still shrinks an image
// that is wider than its column, so a large width fills the column.
func RenderSVGWidth(w Workflow, in Instance, width int) string {
	c := diagram(w, in)
	if width > 0 && c.Width > 0 {
		c.Height = c.Height * width / c.Width
		c.Width = width
	}
	return c.Render("state diagram")
}

// DiagramSVG returns the same diagram as raw SVG markup, for tests and for
// tools that want the file. gnoweb strips raw SVG, so pages use RenderSVG.
func DiagramSVG(w Workflow, in Instance) string {
	return diagram(w, in).String()
}

func diagram(w Workflow, in Instance) *svg.Canvas {
	nodes, index := layout(w)
	edges := groupEdges(w, lastTransition(in))

	// Bounds start with the boxes, then grow to fit curves and labels.
	minX, minY, maxX, maxY := 0, 0, 0, 0
	for i, n := range nodes {
		if i == 0 || n.x < minX {
			minX = n.x
		}
		if i == 0 || n.y < minY {
			minY = n.y
		}
		if i == 0 || n.x+boxW > maxX {
			maxX = n.x + boxW
		}
		if i == 0 || n.y+boxH > maxY {
			maxY = n.y + boxH
		}
	}

	// Labels must not sit on a box or on another label.
	var taken []area
	for _, n := range nodes {
		taken = append(taken, area{n.x - 8, n.y - 8, n.x + boxW + 8, n.y + boxH + 8})
	}

	var shapes []svg.Elem
	for _, e := range edges {
		a, b := nodes[index[e.from]], nodes[index[e.to]]
		mod := ""
		if e.last {
			mod = " last"
		}
		path, head, lx, ly := route(a, b, curved(e, edges, a, b), padFor(b, in.State))
		// Gno refuses mixed concrete types in one variadic append, so one by one.
		shapes = append(shapes, svg.NewPath(path, "none").WithClass("e"+mod))
		shapes = append(shapes, svg.NewPolygon(head, colMuted).WithClass("h"+mod))
		text := clip(e.names, edgeRune)
		lw := 7 * runeCount(text) / 2
		lx, ly, taken = placeLabel(lx, ly, lw, taken)
		minX, maxX = minInt(minX, lx-lw), maxInt(maxX, lx+lw)
		minY, maxY = minInt(minY, ly-14), maxInt(maxY, ly+6)
		shapes = append(shapes, svg.NewText(lx, ly, svgEscape(text), colMuted).WithClass("l"+mod))
	}

	current, review := "", false
	if in.State != "" {
		current, review = in.State, in.NeedsReview
	}
	var boxes []svg.Elem
	for _, n := range nodes {
		boxes = append(boxes, rect(n.x, n.y, boxW, boxH, 6, "n"))
		if n.terminal {
			boxes = append(boxes, rect(n.x+4, n.y+4, boxW-8, boxH-8, 3, "n t"))
		}
		if n.id == current {
			cls := "ring cur"
			if review {
				cls = "ring cur review"
			}
			boxes = append(boxes, rect(n.x-6, n.y-6, boxW+12, boxH+12, 10, cls))
		}
		boxes = append(boxes, svg.NewText(n.x+boxW/2, n.y+boxH/2+5, svgEscape(clip(n.label, labelRune)), colInk).WithClass("s"))
	}

	minX, minY, maxX, maxY = minX-margin, minY-margin, maxX+margin, maxY+margin
	width, height := maxX-minX, maxY-minY
	c := svg.NewCanvas(width, height).WithViewBox(minX, minY, width, height)
	c.AddStyle("text", "font-family:'Source Sans 3','Source Sans Pro',Helvetica,Arial,sans-serif;text-anchor:middle")
	c.AddStyle(".s", "font-size:14px;fill:"+colInk)
	c.AddStyle(".l", "font-size:12px;fill:"+colMuted+";paint-order:stroke;stroke:"+colBg+";stroke-width:4px;stroke-linejoin:round")
	c.AddStyle(".l.last", "fill:"+colHighlight+";font-weight:600")
	c.AddStyle(".n", "fill:"+colSurface+";stroke:"+colMuted+";stroke-width:1.5")
	c.AddStyle(".n.t", "fill:none")
	c.AddStyle(".e", "fill:none;stroke:"+colMuted+";stroke-width:1.5")
	c.AddStyle(".e.last", "stroke:"+colHighlight+";stroke-width:3")
	c.AddStyle(".h", "fill:"+colMuted+";stroke:none")
	c.AddStyle(".h.last", "fill:"+colHighlight)
	c.AddStyle(".ring", "fill:none;stroke:"+colAccent+";stroke-width:3")
	c.AddStyle(".ring.review", "stroke:"+colWarn+";stroke-dasharray:6 4")
	frame := svg.NewRectangle(minX, minY, width, height, colBg)
	frame.Attr.Stroke = colLine
	c.Append(frame)
	c.Append(shapes...)
	c.Append(boxes...)
	return c
}

// layout places every state: the column (layer) is its breadth-first depth
// from the initial state, the row is its order among the states of that
// layer. States that cannot be reached go in one extra layer at the end.
// After maxCols layers the layout snakes into a new band below, running the
// other way, so that the arrow between two bands stays short.
func layout(w Workflow) ([]node, map[string]int) {
	index := map[string]int{}
	nodes := make([]node, len(w.States))
	for i, s := range w.States {
		label := s.Label
		if label == "" {
			label = s.ID
		}
		nodes[i] = node{id: s.ID, label: label, terminal: s.Terminal, layer: -1}
		index[s.ID] = i
	}

	deepest := 0
	if i, ok := index[w.Initial]; ok {
		nodes[i].layer = 0
		queue := []int{i}
		for len(queue) > 0 {
			cur := queue[0]
			queue = queue[1:]
			for _, t := range w.Transitions {
				j, ok := index[t.To]
				if t.From != nodes[cur].id || !ok || nodes[j].layer >= 0 {
					continue
				}
				nodes[j].layer = nodes[cur].layer + 1
				deepest = maxInt(deepest, nodes[j].layer)
				queue = append(queue, j)
			}
		}
	}
	for i := range nodes {
		if nodes[i].layer < 0 {
			nodes[i].layer = deepest + 1
		}
	}

	layers := 0
	for _, n := range nodes {
		layers = maxInt(layers, n.layer+1)
	}
	rows := make([]int, layers) // states per layer
	for _, n := range nodes {
		rows[n.layer]++
	}
	bandTop := []int{0} // y of each band
	for b := 0; b*maxCols < layers; b++ {
		tallest := 0
		for l := b * maxCols; l < (b+1)*maxCols && l < layers; l++ {
			tallest = maxInt(tallest, rows[l])
		}
		bandTop = append(bandTop, bandTop[b]+tallest*rowStep-(rowStep-boxH)+bandGap)
	}

	seen := make([]int, layers)
	for i := range nodes {
		l := nodes[i].layer
		band, col := l/maxCols, l%maxCols
		if band%2 == 1 {
			col = maxCols - 1 - col
		}
		nodes[i].x = col * colStep
		nodes[i].y = bandTop[band] + seen[l]*rowStep
		seen[l]++
	}
	return nodes, index
}

// area is an axis-aligned rectangle given by two corners.
type area struct{ x0, y0, x1, y1 int }

func (a area) hits(b area) bool {
	return a.x0 < b.x1 && b.x0 < a.x1 && a.y0 < b.y1 && b.y0 < a.y1
}

// placeLabel nudges a label of half-width lw, centred on x with its baseline
// at y, up or down until it clears every taken area, then records it.
// If no nearby spot is free it keeps the first one.
func placeLabel(x, y, lw int, taken []area) (int, int, []area) {
	for _, dy := range []int{0, -13, 13, -26, 26, -39, 39} {
		a := area{x - lw - 2, y + dy - 12, x + lw + 2, y + dy + 4}
		free := true
		for _, t := range taken {
			if a.hits(t) {
				free = false
				break
			}
		}
		if free {
			return x, y + dy, append(taken, a)
		}
	}
	return x, y, append(taken, area{x - lw - 2, y - 12, x + lw + 2, y + 4})
}

// lastTransition returns the from and to states of the newest event that
// moved the instance along a transition, or two empty strings.
func lastTransition(in Instance) [2]string {
	for i := len(in.Log) - 1; i >= 0; i-- {
		e := in.Log[i]
		if e.Transition != "" && (e.Kind == KindTransition || e.Kind == KindResolve) {
			return [2]string{e.From, e.To}
		}
	}
	return [2]string{}
}

// groupEdges merges transitions that join the same ordered pair of states,
// keeping the first-declared order.
func groupEdges(w Workflow, last [2]string) []edge {
	var out []edge
	for _, t := range w.Transitions {
		found := false
		for i := range out {
			if out[i].from == t.From && out[i].to == t.To {
				out[i].names += ", " + t.Name
				found = true
				break
			}
		}
		if !found {
			out = append(out, edge{from: t.From, to: t.To, names: t.Name,
				last: last[0] == t.From && last[1] == t.To && last[0] != ""})
		}
	}
	return out
}

// curved says whether an edge needs a bend: anything but a step to the next
// layer, and every edge that has a twin running the other way.
func curved(e edge, all []edge, a, b node) bool {
	if e.from == e.to || b.layer != a.layer+1 {
		return true
	}
	for _, o := range all {
		if o.from == e.to && o.to == e.from {
			return true
		}
	}
	return false
}

// route draws an edge between two boxes. It returns the path data, the
// arrowhead polygon points and the label position.
func route(a, b node, bend bool, endPad float64) (path, head string, lx, ly int) {
	ax, ay := float64(a.x+boxW/2), float64(a.y+boxH/2)
	bx, by := float64(b.x+boxW/2), float64(b.y+boxH/2)

	if a.id == b.id { // self loop over the top edge of the box
		sx, ex, top := ax-24, ax+24, float64(a.y)
		path = "M" + pt(sx, top) + " C" + pt(sx-10, top-44) + " " + pt(ex+10, top-44) + " " + pt(ex, top)
		return path, arrow(ex, top, ex+10, top-44), int(ax), int(top) - 38
	}

	dx, dy := bx-ax, by-ay
	dist := math.Hypot(dx, dy)
	if !bend {
		sx, sy := clipToBox(ax, ay, bx, by, 2)
		ex, ey := clipToBox(bx, by, ax, ay, endPad)
		path = "M" + pt(sx, sy) + " L" + pt(ex, ey)
		// The label sits beside the line, on its left (above a rightward arrow).
		nx, ny := dy/dist, -dx/dist
		return path, arrow(ex, ey, sx, sy), round((sx+ex)/2 + nx*10), round((sy+ey)/2+ny*10) + 4
	}

	// Bend to the left of the direction of travel: forward edges arc up,
	// backward edges arc down, and two twins never share a line.
	bulge := dist * 0.3
	if bulge < 36 {
		bulge = 36
	}
	if math.Abs(dx) < boxW { // same column: swing wide enough to pass beside the boxes between
		bulge = math.Max(bulge, boxW+40)
	}
	nx, ny := dy/dist, -dx/dist
	cx, cy := (ax+bx)/2+nx*bulge, (ay+by)/2+ny*bulge
	sx, sy := clipToBox(ax, ay, cx, cy, 2)
	ex, ey := clipToBox(bx, by, cx, cy, endPad)
	path = "M" + pt(sx, sy) + " Q" + pt(cx, cy) + " " + pt(ex, ey)
	mx, my := (sx+2*cx+ex)/4, (sy+2*cy+ey)/4 // the curve's midpoint
	return path, arrow(ex, ey, cx, cy), round(mx), round(my) + 4
}

// clipToBox moves from the centre (cx, cy) of a state box toward (tx, ty)
// and returns the point where that ray leaves the box grown by pad.
func clipToBox(cx, cy, tx, ty, pad float64) (float64, float64) {
	dx, dy := tx-cx, ty-cy
	t := 1.0
	if dx != 0 {
		t = math.Min(t, (boxW/2+pad)/math.Abs(dx))
	}
	if dy != 0 {
		t = math.Min(t, (boxH/2+pad)/math.Abs(dy))
	}
	return cx + dx*t, cy + dy*t
}

// padFor is the gap an arrow leaves before box b: wider for the current
// state, so the arrowhead stops at its ring instead of under it.
func padFor(b node, current string) float64 {
	if current != "" && b.id == current {
		return 9
	}
	return 2
}

// arrow returns the points of an arrowhead whose tip is (x, y), pointing
// away from (fx, fy).
func arrow(x, y, fx, fy float64) string {
	dx, dy := x-fx, y-fy
	d := math.Hypot(dx, dy)
	if d == 0 {
		return pt(x, y) + " " + pt(x, y) + " " + pt(x, y)
	}
	ux, uy := dx/d, dy/d
	bx, by := x-ux*11, y-uy*11
	return pt(x, y) + " " + pt(bx-uy*5, by+ux*5) + " " + pt(bx+uy*5, by-ux*5)
}

func rect(x, y, w, h, r int, class string) *svg.Rectangle {
	b := svg.NewRectangle(x, y, w, h, "none").WithClass(class)
	b.RX, b.RY = r, r
	return b
}

func pt(x, y float64) string {
	return strconv.Itoa(round(x)) + "," + strconv.Itoa(round(y))
}

func round(f float64) int {
	return int(math.Round(f))
}

// svgEscape makes a user-supplied label safe as SVG text: the svg helper
// writes Text verbatim (svg.gno, Text.String).
func svgEscape(s string) string {
	return sanitize.HTMLEscape(s)
}

// clip shortens s to at most n runes, ending with an ellipsis when cut.
func clip(s string, n int) string {
	r := []rune(s)
	if len(r) <= n {
		return s
	}
	return string(r[:n-1]) + "…"
}

func runeCount(s string) int {
	return len([]rune(s))
}

func minInt(a, b int) int {
	if a < b {
		return a
	}
	return b
}

func maxInt(a, b int) int {
	if a > b {
		return a
	}
	return b
}
