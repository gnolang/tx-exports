package diagram

import (
	"math"
	"strconv"
	"strings"

	"gno.land/p/nym-bobkit001/svg/v0"
	"gno.land/p/nym-bobkit001/ui/v1"
)

// Amount is a flow of value from one node to another.
type Amount struct {
	From, To string // node IDs
	Value    float64
}

// Limits of a Sankey chart.
const (
	MaxSankeyNodes = 30
	MaxAmounts     = 60
)

// Sankey geometry, in px.
const (
	barW       = 14.0
	barGap     = 16.0
	sankeyH    = 300.0
	labelPad   = 6.0
	minBand    = 1.0
	bandAlpha  = "0.38"
	valueColor = svg.Ink
)

// snode is a Sankey node being laid out.
type snode struct {
	Node
	label       string
	color       string
	in, out     float64
	col         int
	order       float64
	y, h        float64 // top and height of its bar
	inAt, outAt float64 // where the next band enters and leaves
	incoming    []int
	outgoing    []int
}

func (n snode) used() bool { return len(n.incoming)+len(n.outgoing) > 0 }

// Sankey draws flows between nodes in columns, from the sources on the
// left to where the value ends up on the right. Each band is as wide as
// its amount, and each node's bar as tall as the larger of what comes in
// and what goes out. Flows must not loop. Node Shapes are ignored.
func Sankey(title string, nodes []Node, flows []Amount, o Options) string {
	if len(nodes) == 0 || len(flows) == 0 {
		return errorBlock("a Sankey chart needs nodes and at least one flow")
	}
	if len(nodes) > MaxSankeyNodes || len(flows) > MaxAmounts {
		return errorBlock("a Sankey chart has at most " + itoa(MaxSankeyNodes) + " nodes and " + itoa(MaxAmounts) + " flows")
	}
	ns := make([]snode, 0, len(nodes))
	index := map[string]int{}
	for i, n := range nodes {
		if n.ID == "" {
			return errorBlock("every node needs an ID")
		}
		if _, dup := index[n.ID]; dup {
			return errorBlock("two nodes share the ID " + strconvQuote(n.ID))
		}
		index[n.ID] = i
		label := clean(n.Label)
		if label == "" {
			label = clean(n.ID)
		}
		ns = append(ns, snode{Node: n, label: label, color: pick(n.Color, svg.Color(i))})
	}
	for i, f := range flows {
		a, ok := index[f.From]
		if !ok {
			return errorBlock("a flow starts at " + strconvQuote(f.From) + ", which is not a node")
		}
		b, ok := index[f.To]
		if !ok {
			return errorBlock("a flow ends at " + strconvQuote(f.To) + ", which is not a node")
		}
		if a == b {
			return errorBlock("a flow cannot go from " + strconvQuote(f.From) + " to itself")
		}
		if !(f.Value > 0) || math.IsInf(f.Value, 0) {
			return errorBlock("every flow needs a positive value")
		}
		ns[a].out += f.Value
		ns[b].in += f.Value
		ns[a].outgoing = append(ns[a].outgoing, i)
		ns[b].incoming = append(ns[b].incoming, i)
	}
	// Columns: the longest path from a source, found in topological order;
	// a loop leaves nodes unvisited.
	indeg := make([]int, len(ns))
	for _, f := range flows {
		indeg[index[f.To]]++
	}
	queue := []int{}
	for i := range ns {
		if indeg[i] == 0 {
			queue = append(queue, i)
		}
	}
	seen := 0
	for len(queue) > 0 {
		v := queue[0]
		queue = queue[1:]
		seen++
		for _, fi := range ns[v].outgoing {
			t := index[flows[fi].To]
			if ns[v].col+1 > ns[t].col {
				ns[t].col = ns[v].col + 1
			}
			indeg[t]--
			if indeg[t] == 0 {
				queue = append(queue, t)
			}
		}
	}
	if seen < len(ns) {
		return errorBlock("flows must not loop back to a node they came from")
	}
	// A node with nothing out but flows in sits in the last column, so
	// every end point lines up on the right.
	cols := 0
	for _, n := range ns {
		if n.used() && n.col+1 > cols {
			cols = n.col + 1
		}
	}
	for i := range ns {
		if len(ns[i].outgoing) == 0 && len(ns[i].incoming) > 0 {
			ns[i].col = cols - 1
		}
	}
	// A node no flow touches is left out, so a chart fed live numbers
	// does not draw an empty bar when one of them is zero.
	rows := make([][]int, cols)
	for i := range ns {
		if !ns[i].used() {
			continue
		}
		ns[i].order = float64(len(rows[ns[i].col]))
		rows[ns[i].col] = append(rows[ns[i].col], i)
	}
	// Scale: the fullest column fills the height, less its gaps.
	scale := math.Inf(1)
	for _, row := range rows {
		total := 0.0
		for _, v := range row {
			total += math.Max(ns[v].in, ns[v].out)
		}
		if total <= 0 {
			continue
		}
		room := sankeyH - float64(len(row)-1)*barGap
		if sc := room / total; sc < scale {
			scale = sc
		}
	}
	// Order each column by the weighted mean position of its neighbors,
	// a few sweeps each way, to cut crossings.
	for pass := 0; pass < 4; pass++ {
		for c := 1; c < cols; c++ {
			sankeyReorder(ns, flows, index, rows[c], true)
		}
		for c := cols - 2; c >= 0; c-- {
			sankeyReorder(ns, flows, index, rows[c], false)
		}
	}
	// Place bars, each column centered.
	for _, row := range rows {
		total := 0.0
		for i, v := range row {
			ns[v].h = math.Max(math.Max(ns[v].in, ns[v].out)*scale, minBand)
			if i > 0 {
				total += barGap
			}
			total += ns[v].h
		}
		y := (sankeyH - total) / 2
		for _, v := range row {
			ns[v].y = y
			y += ns[v].h + barGap
		}
	}
	w := 640.0
	if o.Width > 0 {
		w = clampF(o.Width, 320, 1200)
	}
	step := 0.0
	if cols > 1 {
		step = (w - 2*margin - barW) / float64(cols-1)
	}
	x := func(c int) float64 { return margin + float64(c)*step }
	d := svg.New(w, sankeyH+2*margin)
	d.Title(clean(title))
	d.Raw(themeStyle)
	// Bands: each node stacks the bands it sends in the order of their
	// targets and the bands it receives in the order of their sources, so
	// bands do not cross at the bars.
	thick := func(fi int) float64 { return math.Max(flows[fi].Value*scale, minBand) }
	from := make([]float64, len(flows))
	to := make([]float64, len(flows))
	for i := range ns {
		out := sortedBy(ns[i].outgoing, func(fi int) float64 { return ns[index[flows[fi].To]].y })
		at := ns[i].y
		for _, fi := range out {
			from[fi] = at
			at += thick(fi)
		}
		in := sortedBy(ns[i].incoming, func(fi int) float64 { return ns[index[flows[fi].From]].y })
		at = ns[i].y
		for _, fi := range in {
			to[fi] = at
			at += thick(fi)
		}
	}
	for fi, f := range flows {
		a, b := ns[index[f.From]], ns[index[f.To]]
		t := thick(fi)
		x0, x1 := x(a.col)+barW, x(b.col)
		y0, y1 := from[fi]+margin, to[fi]+margin
		xm := (x0 + x1) / 2
		p := "M " + svg.N(x0) + "," + svg.N(y0) +
			" C " + svg.N(xm) + "," + svg.N(y0) + " " + svg.N(xm) + "," + svg.N(y1) + " " + svg.N(x1) + "," + svg.N(y1) +
			" L " + svg.N(x1) + "," + svg.N(y1+t) +
			" C " + svg.N(xm) + "," + svg.N(y1+t) + " " + svg.N(xm) + "," + svg.N(y0+t) + " " + svg.N(x0) + "," + svg.N(y0+t) + " Z"
		d.Path(p, a.color, "fill-opacity", bandAlpha)
	}
	var links, text, alt []string
	for _, n := range ns {
		if !n.used() {
			continue
		}
		bx := x(n.col)
		d.Rect(bx, n.y+margin, barW, n.h, 2, n.color)
		label := n.label + "  " + formatValue(math.Max(n.in, n.out), o.Suffix)
		cy := n.y + margin + n.h/2 + 4
		if n.col == cols-1 && cols > 1 {
			d.Text(bx-labelPad, cy, label, 12, svg.End, valueColor, 600, "class", "t")
		} else {
			d.Text(bx+barW+labelPad, cy, label, 12, svg.Start, valueColor, 600, "class", "t")
		}
		if n.Href != "" {
			links = append(links, ui.Link(n.label, n.Href))
		}
	}
	for _, f := range flows {
		s := ns[index[f.From]].label + " → " + ns[index[f.To]].label + ": " + formatValue(f.Value, o.Suffix)
		text = append(text, ui.Text(s))
		alt = append(alt, s)
	}
	head := "Sankey chart"
	if title != "" {
		head += ", " + clean(title)
	}
	return finish(title, d.Image(altJoin(head, alt)), links, text, o)
}

// sankeyReorder sorts a column by the value-weighted mean position of each
// node's neighbors in the column before it (in) or after it (!in).
func sankeyReorder(ns []snode, flows []Amount, index map[string]int, row []int, in bool) {
	key := make([]float64, len(row))
	for i, v := range row {
		sum, weight := 0.0, 0.0
		list := ns[v].outgoing
		if in {
			list = ns[v].incoming
		}
		for _, fi := range list {
			other := index[flows[fi].To]
			if in {
				other = index[flows[fi].From]
			}
			sum += ns[other].order * flows[fi].Value
			weight += flows[fi].Value
		}
		if weight > 0 {
			key[i] = sum / weight
		} else {
			key[i] = ns[v].order
		}
	}
	for i := 1; i < len(row); i++ {
		for j := i; j > 0 && key[j] < key[j-1]; j-- {
			key[j], key[j-1] = key[j-1], key[j]
			row[j], row[j-1] = row[j-1], row[j]
		}
	}
	for i, v := range row {
		ns[v].order = float64(i)
	}
}

// sortedBy returns a copy of xs sorted by key, keeping ties in order.
func sortedBy(xs []int, key func(int) float64) []int {
	out := append([]int(nil), xs...)
	for i := 1; i < len(out); i++ {
		for j := i; j > 0 && key(out[j]) < key(out[j-1]); j-- {
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	return out
}

// formatValue writes a value compactly: 950, 1.2k, 3.4M, 5.6B.
func formatValue(v float64, suffix string) string {
	unit := ""
	switch a := math.Abs(v); {
	case a >= 1e9:
		v, unit = v/1e9, "B"
	case a >= 1e6:
		v, unit = v/1e6, "M"
	case a >= 1e3:
		v, unit = v/1e3, "k"
	}
	s := strconv.FormatFloat(v, 'f', 1, 64)
	s = strings.TrimSuffix(s, ".0")
	return s + unit + suffix
}
