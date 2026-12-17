package diagram

import (
	"strings"

	"gno.land/p/nym-bobkit001/svg/v0"
	"gno.land/p/nym-bobkit001/ui/v1"
)

// Flow draws a flowchart. Nodes are placed in layers along the direction
// of the edges; an edge that goes back up the flow (a loop) is drawn around
// the side, and one from a node to itself as a small loop.
func Flow(title string, nodes []Node, edges []Edge, o Options) string {
	g, err := newGraph(nodes, edges, "")
	if err != "" {
		return errorBlock(err)
	}
	return g.draw(title, "Flowchart", o)
}

// Machine is a state diagram: the states, the transitions between them,
// where it starts and the state it is in now.
type Machine struct {
	States      []Node
	Transitions []Edge
	Start       string   // the first state; a dot points to it
	Current     string   // the state now, highlighted; may be empty
	Final       []string // states that end it, drawn with a double border
}

// State draws a state diagram. States are gray, the current one in color
// with a ring, and the start dot and final states follow the usual
// notation.
func State(title string, m Machine, o Options) string {
	if m.Start == "" && len(m.States) > 0 {
		m.Start = m.States[0].ID
	}
	g, err := newGraph(m.States, m.Transitions, m.Start)
	if err != "" {
		return errorBlock(err)
	}
	if m.Current != "" {
		i, ok := g.index[m.Current]
		if !ok {
			return errorBlock("the current state " + strconvQuote(m.Current) + " is not one of the states")
		}
		g.nodes[i].current = true
	}
	for _, f := range m.Final {
		i, ok := g.index[f]
		if !ok {
			return errorBlock("the final state " + strconvQuote(f) + " is not one of the states")
		}
		g.nodes[i].final = true
	}
	for i := range g.nodes {
		if !g.nodes[i].dot {
			g.nodes[i].color = pick(g.nodes[i].Color, stateColor)
		}
	}
	return g.draw(title, "State diagram", o)
}

// gnode is a node being laid out.
type gnode struct {
	Node
	dot     bool // the start dot of a state diagram
	dummy   bool // a waypoint of an edge that crosses layers
	current bool
	final   bool
	color   string
	label   string
	lines   []string // the label as drawn: one or two lines
	w, h    float64  // drawn size
	layer   int
	order   float64
	x, y    float64 // center, in layout coordinates (x across, y along)
}

// gedge is an edge being laid out.
type gedge struct {
	Edge
	from, to int
	back     bool  // goes against the flow
	via      []int // waypoints, one per layer it crosses
}

type graph struct {
	nodes []gnode
	edges []gedge
	segs  [][2]int // links between neighboring layers, waypoints included
	index map[string]int
	start int // the start dot, or -1
}

func strconvQuote(s string) string { return "\"" + clean(s) + "\"" }

func newGraph(nodes []Node, edges []Edge, start string) (*graph, string) {
	if len(nodes) == 0 {
		return nil, "a diagram needs at least one node"
	}
	if len(nodes) > MaxNodes {
		return nil, "a diagram has at most " + itoa(MaxNodes) + " nodes"
	}
	if len(edges) > MaxEdges {
		return nil, "a diagram has at most " + itoa(MaxEdges) + " edges"
	}
	g := &graph{index: map[string]int{}, start: -1}
	for _, n := range nodes {
		if n.ID == "" {
			return nil, "every node needs an ID"
		}
		if _, dup := g.index[n.ID]; dup {
			return nil, "two nodes share the ID " + strconvQuote(n.ID)
		}
		g.index[n.ID] = len(g.nodes)
		label := clean(n.Label)
		if label == "" {
			label = clean(n.ID)
		}
		gn := gnode{Node: n, label: label, color: pick(n.Color, defaultColor)}
		if gn.Shape == Decision {
			gn.lines = wrapN(label, decisionRoom, 3)
			gn.w, gn.h = diamondSize(gn.lines)
		} else {
			gn.lines = wrap(label, maxNodeW-2*padX)
			gn.w = clampF(widestLine(gn.lines)+2*padX+1, minNodeW, maxNodeW)
			gn.h = nodeH
			if len(gn.lines) == 2 {
				gn.h += lineGap
			}
		}
		g.nodes = append(g.nodes, gn)
	}
	for _, e := range edges {
		from, ok := g.index[e.From]
		if !ok {
			return nil, "an edge starts at " + strconvQuote(e.From) + ", which is not a node"
		}
		to, ok := g.index[e.To]
		if !ok {
			return nil, "an edge ends at " + strconvQuote(e.To) + ", which is not a node"
		}
		g.edges = append(g.edges, gedge{Edge: e, from: from, to: to})
	}
	if start != "" {
		s, ok := g.index[start]
		if !ok {
			return nil, "the start state " + strconvQuote(start) + " is not one of the states"
		}
		g.start = len(g.nodes)
		g.nodes = append(g.nodes, gnode{dot: true, w: 2 * startDot, h: 2 * startDot})
		g.edges = append(g.edges, gedge{from: g.start, to: s})
	}
	return g, ""
}

func clampF(v, lo, hi float64) float64 {
	if v < lo {
		return lo
	}
	if v > hi {
		return hi
	}
	return v
}

// layout assigns layers and positions. Across and along are the node
// sizes across the flow and along it.
func (g *graph) layout(dir Direction) {
	n := len(g.nodes)
	// Find the edges that close a loop with a depth-first search, the start
	// dot first so a state diagram flows from it.
	state := make([]int, n) // 0 new, 1 on the path, 2 done
	out := make([][]int, n)
	for i, e := range g.edges {
		out[e.from] = append(out[e.from], i)
	}
	var visit func(v int)
	visit = func(v int) {
		state[v] = 1
		for _, ei := range out[v] {
			t := g.edges[ei].to
			switch state[t] {
			case 0:
				visit(t)
			case 1:
				g.edges[ei].back = true
			}
		}
		state[v] = 2
	}
	if g.start >= 0 {
		visit(g.start)
	}
	for v := 0; v < n; v++ {
		if state[v] == 0 {
			visit(v)
		}
	}
	// Layer: the longest path over forward edges.
	indeg := make([]int, n)
	for _, e := range g.edges {
		if !e.back {
			indeg[e.to]++
		}
	}
	queue := []int{}
	for v := 0; v < n; v++ {
		if indeg[v] == 0 {
			queue = append(queue, v)
		}
	}
	for len(queue) > 0 {
		v := queue[0]
		queue = queue[1:]
		for _, ei := range out[v] {
			e := g.edges[ei]
			if e.back {
				continue
			}
			if g.nodes[v].layer+1 > g.nodes[e.to].layer {
				g.nodes[e.to].layer = g.nodes[v].layer + 1
			}
			indeg[e.to]--
			if indeg[e.to] == 0 {
				queue = append(queue, e.to)
			}
		}
	}
	layers := 0
	for _, nd := range g.nodes {
		if nd.layer+1 > layers {
			layers = nd.layer + 1
		}
	}
	// An edge across several layers gets a waypoint on each layer between,
	// which is ordered like a node, so the edge runs between boxes rather
	// than through them.
	for ei := range g.edges {
		e := &g.edges[ei]
		if e.back {
			continue
		}
		prev := e.from
		for l := g.nodes[e.from].layer + 1; l < g.nodes[e.to].layer; l++ {
			g.nodes = append(g.nodes, gnode{dummy: true, layer: l, w: waypoint, h: waypoint})
			v := len(g.nodes) - 1
			e.via = append(e.via, v)
			g.segs = append(g.segs, [2]int{prev, v})
			prev = v
		}
		g.segs = append(g.segs, [2]int{prev, e.to})
	}
	rows := make([][]int, layers)
	for v := range g.nodes {
		l := g.nodes[v].layer
		g.nodes[v].order = float64(len(rows[l]))
		rows[l] = append(rows[l], v)
	}
	// Order each layer by the mean position of its neighbors, a few sweeps
	// down and up, to cut crossings.
	for pass := 0; pass < 4; pass++ {
		for l := 1; l < layers; l++ {
			g.reorder(rows[l], -1)
		}
		for l := layers - 2; l >= 0; l-- {
			g.reorder(rows[l], 1)
		}
	}
	// Place: layers along the flow, nodes across it, each layer centered.
	across := func(v int) float64 {
		if dir == Right {
			return g.nodes[v].h
		}
		return g.nodes[v].w
	}
	along := func(v int) float64 {
		if dir == Right {
			return g.nodes[v].w
		}
		return g.nodes[v].h
	}
	widest := 0.0
	spans := make([]float64, layers)
	for l, row := range rows {
		s := 0.0
		for i, v := range row {
			if i > 0 {
				s += orderGap
			}
			s += across(v)
		}
		spans[l] = s
		if s > widest {
			widest = s
		}
	}
	// The gap before a layer fits the longest label on an edge into it,
	// since a label sits just before the node it points to.
	gaps := make([]float64, layers)
	for _, e := range g.edges {
		l := clean(e.Label)
		if l == "" || e.back || e.from == e.to {
			continue
		}
		need := chipH + 12 + arrowLen + 30
		if dir == Right {
			need = svg.TextWidth(l, chipSize) + 24 + arrowLen + 30
		}
		t := g.nodes[e.to].layer
		if need > gaps[t] {
			gaps[t] = need
		}
	}
	pos := 0.0
	for l, row := range rows {
		if l > 0 {
			gap := layerGap
			if gaps[l] > gap {
				gap = gaps[l]
			}
			pos += gap
		}
		depth := 0.0
		for _, v := range row {
			if a := along(v); a > depth {
				depth = a
			}
		}
		x := (widest - spans[l]) / 2
		for _, v := range row {
			g.nodes[v].x = x + across(v)/2
			g.nodes[v].y = pos + depth/2
			x += across(v) + orderGap
		}
		pos += depth
	}
}

// reorder sorts a layer by the mean order of each node's neighbors in the
// layer before it (side -1) or after it (side 1).
func (g *graph) reorder(row []int, side int) {
	key := make([]float64, len(row))
	for i, v := range row {
		sum, count := 0.0, 0
		for _, sg := range g.segs {
			other := -1
			switch {
			case sg[1] == v && g.nodes[sg[0]].layer-g.nodes[v].layer == side:
				other = sg[0]
			case sg[0] == v && g.nodes[sg[1]].layer-g.nodes[v].layer == side:
				other = sg[1]
			}
			if other >= 0 {
				sum += g.nodes[other].order
				count++
			}
		}
		if count > 0 {
			key[i] = sum / float64(count)
		} else {
			key[i] = g.nodes[v].order
		}
	}
	// Insertion sort: stable, and a layer is short.
	for i := 1; i < len(row); i++ {
		for j := i; j > 0 && key[j] < key[j-1]; j-- {
			key[j], key[j-1] = key[j-1], key[j]
			row[j], row[j-1] = row[j-1], row[j]
		}
	}
	for i, v := range row {
		g.nodes[v].order = float64(i)
	}
}

// pt maps layout coordinates (x across the flow, y along it) to the page.
func pt(dir Direction, x, y float64) (float64, float64) {
	if dir == Right {
		return y, x
	}
	return x, y
}

func (g *graph) draw(title, kind string, o Options) string {
	dir := o.Direction
	if dir != Right {
		dir = Down
	}
	g.layout(dir)
	// Extent across and along the flow, before the loops on the side.
	acrossMax, alongMax := 0.0, 0.0
	for _, nd := range g.nodes {
		a, b := nd.w, nd.h
		if dir == Right {
			a, b = nd.h, nd.w
		}
		if v := nd.x + a/2; v > acrossMax {
			acrossMax = v
		}
		if v := nd.y + b/2; v > alongMax {
			alongMax = v
		}
	}
	loops := 0
	for _, e := range g.edges {
		if e.back && e.from != e.to {
			loops++
		}
	}
	side := acrossMax + loopGap
	acrossTotal := acrossMax
	if loops > 0 {
		// A loop's curve reaches three quarters of the way to its lane;
		// leave room for its label there.
		lane := side + float64(loops-1)*loopGap/2
		acrossTotal = 0.25*acrossMax + 0.75*lane + chipH/2 + 4
	} else {
		for _, e := range g.edges {
			if e.from == e.to {
				acrossTotal = acrossMax + loopGap
			}
		}
	}
	w, h := acrossTotal+2*margin, alongMax+2*margin
	if dir == Right {
		w, h = alongMax+2*margin, acrossTotal+2*margin
	}
	d := svg.New(w, h)
	d.Title(clean(title))
	d.Raw(themeStyle)
	ox, oy := margin, margin
	// Edges first, so nodes sit on top of them.
	loop := 0
	var chips []chipAt
	for _, e := range g.edges {
		a, b := g.nodes[e.from], g.nodes[e.to]
		ea := []string{"stroke", edgeColor, "stroke-width", "1.5", "class", "e"}
		if e.Dashed {
			ea = append(ea, "stroke-dasharray", "5 4")
		}
		var lx, ly float64
		switch {
		case e.from == e.to:
			// A small loop on the far side of the node.
			r := halfAcross(dir, a)
			x0, y0 := a.x+r, a.y-7
			x1, y1 := a.x+r, a.y+7
			d.Path(newPath(dir, ox, oy).M(x0, y0).C(x0+30, y0-18, x1+30, y1+18, x1+arrowLen, y1).String(), "none", ea...)
			arrow(d, dir, ox, oy, x1, y1, -1, 0)
			lx, ly = a.x+r+30, a.y
		case e.back:
			// Around the side, from the far side of one node to the other.
			lane := side + float64(loop)*loopGap/2
			loop++
			ra, rb := halfAcross(dir, a), halfAcross(dir, b)
			x0, y0 := a.x+ra, a.y
			x1, y1 := b.x+rb, b.y
			d.Path(newPath(dir, ox, oy).M(x0, y0).C(lane, y0, lane, y1, x1+arrowLen, y1).String(), "none", ea...)
			arrow(d, dir, ox, oy, x1, y1, -1, 0)
			lx, ly = 0.125*(x0+x1)+0.75*lane, (y0+y1)/2
		default:
			fa, fb := halfAlong(dir, a), halfAlong(dir, b)
			x0, y0 := a.x, a.y+fa
			x1, y1 := b.x, b.y-fb
			// Through the waypoints first, each a smooth bend.
			pb := newPath(dir, ox, oy).M(x0, y0)
			for _, v := range e.via {
				w := g.nodes[v]
				m := (y0 + w.y) / 2
				pb.C(x0, m, w.x, m, w.x, w.y)
				x0, y0 = w.x, w.y
			}
			// Curve to a point before the node, then run straight into it,
			// so the label sits on a straight stretch and labels of edges
			// fanning out stay apart.
			straight := 0.0
			if l := clean(e.Label); l != "" {
				straight = chipH + 12
				if dir == Right {
					straight = svg.TextWidth(l, chipSize) + 24
				}
			}
			bend := y1 - arrowLen - straight
			if bend < y0 {
				bend = y0
			}
			mid := (y0 + bend) / 2
			pb.C(x0, mid, x1, mid, x1, bend).L(x1, y1-arrowLen)
			d.Path(pb.String(), "none", ea...)
			arrow(d, dir, ox, oy, x1, y1, 0, 1)
			lx, ly = x1, bend+straight/2
		}
		if l := clean(e.Label); l != "" {
			px, py := pt(dir, lx, ly)
			chips = append(chips, chipAt{px + ox, py + oy, l})
		}
	}
	for _, nd := range g.nodes {
		drawNode(d, dir, ox, oy, nd)
	}
	for _, c := range chips {
		chip(d, c)
	}
	// Links, text version and alt text.
	var links, text, alt []string
	for _, nd := range g.nodes {
		if nd.dot || nd.dummy {
			continue
		}
		if nd.Href != "" {
			links = append(links, ui.Link(nd.label, nd.Href))
		}
	}
	for _, e := range g.edges {
		if g.nodes[e.from].dot {
			s := "Starts at " + g.nodes[e.to].label
			text = append(text, ui.Text(s))
			alt = append(alt, s)
			continue
		}
		s := g.nodes[e.from].label + " to " + g.nodes[e.to].label
		if l := clean(e.Label); l != "" {
			s += " (" + l + ")"
		}
		text = append(text, ui.Text(s))
		alt = append(alt, s)
	}
	for _, nd := range g.nodes {
		if nd.current {
			s := "Now: " + nd.label
			text = append([]string{ui.Bold(s)}, text...)
			alt = append([]string{s}, alt...)
		}
	}
	head := kind
	if title != "" {
		head += ", " + clean(title)
	}
	return finish(title, d.Image(altJoin(head, alt)), links, text, o)
}

func halfAcross(dir Direction, n gnode) float64 {
	if dir == Right {
		return n.h / 2
	}
	return n.w / 2
}

func halfAlong(dir Direction, n gnode) float64 {
	if dir == Right {
		return n.w / 2
	}
	return n.h / 2
}

// pathB builds an SVG path from layout points, mapped to the page and
// offset.
type pathB struct {
	dir    Direction
	ox, oy float64
	s      string
}

func newPath(dir Direction, ox, oy float64) *pathB { return &pathB{dir: dir, ox: ox, oy: oy} }

func (p *pathB) pt(x, y float64) {
	px, py := pt(p.dir, x, y)
	p.s += svg.N(px+p.ox) + "," + svg.N(py+p.oy) + " "
}

func (p *pathB) M(x, y float64) *pathB {
	p.s += "M "
	p.pt(x, y)
	return p
}

func (p *pathB) L(x, y float64) *pathB {
	p.s += "L "
	p.pt(x, y)
	return p
}

func (p *pathB) C(x1, y1, x2, y2, x, y float64) *pathB {
	p.s += "C "
	p.pt(x1, y1)
	p.pt(x2, y2)
	p.pt(x, y)
	return p
}

func (p *pathB) Z() *pathB {
	p.s += "Z"
	return p
}

func (p *pathB) String() string { return p.s }

// arrow draws an arrowhead with its tip at the layout point x, y, pointing
// along (dx, dy) in layout coordinates.
func arrow(d *svg.Doc, dir Direction, ox, oy, x, y, dx, dy float64) {
	bx, by := x-dx*arrowLen, y-dy*arrowLen
	px, py := -dy*arrowHalf, dx*arrowHalf
	d.Path(newPath(dir, ox, oy).M(x, y).L(bx+px, by+py).L(bx-px, by-py).Z().String(), edgeColor, "class", "a")
}

// chipAt is an edge label and where its center goes on the page.
type chipAt struct {
	x, y float64
	text string
}

// chip draws an edge label: light text on a dark rounded tag, which reads
// on both themes.
func chip(d *svg.Doc, c chipAt) {
	w := svg.TextWidth(c.text, chipSize) + 12
	d.Rect(c.x-w/2, c.y-chipH/2, w, chipH, chipH/2, chipColor)
	d.Text(c.x, c.y+4, c.text, chipSize, svg.Middle, labelColor, 600)
}

func drawNode(d *svg.Doc, dir Direction, ox, oy float64, nd gnode) {
	if nd.dummy {
		return
	}
	cx, cy := pt(dir, nd.x, nd.y)
	cx += ox
	cy += oy
	if nd.dot {
		d.Circle(cx, cy, startDot, edgeColor, "class", "a")
		return
	}
	x, y := cx-nd.w/2, cy-nd.h/2
	switch {
	case nd.Shape == Decision:
		d.Path("M "+svg.N(cx)+","+svg.N(y)+" L "+svg.N(x+nd.w)+","+svg.N(cy)+" L "+svg.N(cx)+","+svg.N(y+nd.h)+" L "+svg.N(x)+","+svg.N(cy)+" Z", nd.color)
	case nd.Shape == Round:
		d.Rect(x, y, nd.w, nd.h, nd.h/2, nd.color)
	default:
		d.Rect(x, y, nd.w, nd.h, 6, nd.color)
	}
	if nd.final {
		d.Rect(x+3, y+3, nd.w-6, nd.h-6, 4, "none", "stroke", labelColor, "stroke-width", "1.5")
	}
	if nd.current {
		gap := currentGap
		d.Rect(x-gap, y-gap, nd.w+2*gap, nd.h+2*gap, 8, "none", "stroke", nd.color, "stroke-width", "2")
	}
	y0 := cy + 4.5 - float64(len(nd.lines)-1)*lineGap/2
	for i, l := range nd.lines {
		d.Text(cx, y0+float64(i)*lineGap, l, fontSize, svg.Middle, labelColor, 600)
	}
}

// widestLine is the width of the widest of lines.
func widestLine(lines []string) float64 {
	widest := 0.0
	for _, l := range lines {
		if tw := svg.TextWidth(l, fontSize); tw > widest {
			widest = tw
		}
	}
	return widest
}

// diamondSize fits a diamond around its text. A box of text w by h fits
// inside a diamond W by H when w/W + h/H <= 1, so the diamond is about
// twice the text in each direction: here the text takes just over half
// the width and under half the height, with room to spare.
func diamondSize(lines []string) (float64, float64) {
	tw := widestLine(lines) + 10
	th := float64(len(lines)-1)*lineGap + fontSize + 10
	w := 1.9 * tw
	h := th / (1 - tw/w)
	if h < decisionH {
		h = decisionH
	}
	return w, h
}

// wrap splits a label into at most two lines that fit room, at spaces,
// shortening the second line if it still does not fit.
func wrap(s string, room float64) []string { return wrapN(s, room, 2) }

// wrapN splits a label into at most n lines that fit room, at spaces,
// shortening the last line if the rest still does not fit.
func wrapN(s string, room float64, n int) []string {
	var lines []string
	words := strings.Fields(s)
	for len(words) > 0 {
		if len(lines) == n-1 {
			lines = append(lines, svg.Truncate(strings.Join(words, " "), fontSize, room))
			break
		}
		line, i := "", 0
		for ; i < len(words); i++ {
			next := words[i]
			if line != "" {
				next = line + " " + words[i]
			}
			if svg.TextWidth(next, fontSize) > room {
				break
			}
			line = next
		}
		if line == "" { // one word wider than room
			line, i = svg.Truncate(words[0], fontSize, room), 1
		}
		lines = append(lines, line)
		words = words[i:]
	}
	if len(lines) == 0 {
		return []string{""}
	}
	return lines
}
