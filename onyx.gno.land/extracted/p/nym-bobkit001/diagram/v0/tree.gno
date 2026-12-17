package diagram

import (
	"gno.land/p/nym-bobkit001/svg/v0"
	"gno.land/p/nym-bobkit001/ui/v1"
)

// TreeNode is one node of a Tree and the nodes under it.
type TreeNode struct {
	Label    string
	Href     string // optional; listed as a link under the tree
	Color    string // "#RRGGBB"; default from the palette, by depth
	Children []TreeNode
}

// placed is a tree node with its position: x across the tree, a0 and a1
// where it starts and ends along it.
type placed struct {
	label, href, color string
	parent             int
	depth              int
	x, w               float64
	a0, a1             float64
}

const (
	maxTreeDepth = 8
	rowGap       = 12.0 // between leaves stacked in a tree drawn Right
	treeLayerGap = 40.0 // between depths in a tree drawn Right
)

// Tree draws a hierarchy: each parent centered on its children, each
// depth in its own color. Down (the default) puts the root on top and is
// wide; Right puts it on the left and stacks the leaves, so a tree with
// many leaves, such as a site map, still fits a phone.
func Tree(title string, root TreeNode, o Options) string {
	dir := o.Direction
	if dir != Right {
		dir = Down
	}
	var ps []placed
	next := 0.0 // where the next leaf goes, across
	tooBig := false
	// size is a node's extent across the tree, gap the space between two.
	size := func(w float64) float64 {
		if dir == Right {
			return nodeH
		}
		return w
	}
	gap := orderGap
	if dir == Right {
		gap = rowGap
	}
	var walk func(n TreeNode, parent, depth int) int
	walk = func(n TreeNode, parent, depth int) int {
		if len(ps) >= MaxTreeSize || depth >= maxTreeDepth {
			tooBig = true
			return -1
		}
		label := clean(n.Label)
		w := clampF(svg.TextWidth(label, fontSize)+2*padX, minNodeW, maxNodeW)
		i := len(ps)
		ps = append(ps, placed{label: label, href: n.Href, color: pick(n.Color, svg.Color(depth)), parent: parent, depth: depth, w: w})
		first, last := -1, -1
		for _, c := range n.Children {
			j := walk(c, i, depth+1)
			if j < 0 {
				continue
			}
			if first < 0 {
				first = j
			}
			last = j
		}
		if first < 0 {
			ps[i].x = next + size(w)/2
			next += size(w) + gap
		} else {
			ps[i].x = (ps[first].x + ps[last].x) / 2
			// A parent bigger than its children pushes what follows.
			if right := ps[i].x + size(w)/2 + gap; right > next {
				next = right
			}
		}
		return i
	}
	walk(root, -1, 0)
	if tooBig {
		return errorBlock("a tree has at most " + itoa(MaxTreeSize) + " nodes and " + itoa(maxTreeDepth) + " levels")
	}
	// Along the tree: Down gives every depth one row of boxes; Right gives
	// every depth a column as wide as its widest box.
	depth := 0
	for _, p := range ps {
		if p.depth > depth {
			depth = p.depth
		}
	}
	start := make([]float64, depth+2)
	for k := 0; k <= depth; k++ {
		step := nodeH + layerGap
		if dir == Right {
			widest := 0.0
			for _, p := range ps {
				if p.depth == k && p.w > widest {
					widest = p.w
				}
			}
			step = widest + treeLayerGap
		}
		start[k+1] = start[k] + step
	}
	minX, maxX, along := 0.0, 0.0, 0.0
	for i := range ps {
		p := &ps[i]
		p.a0 = start[p.depth]
		if dir == Right {
			p.a1 = p.a0 + p.w
		} else {
			p.a1 = p.a0 + nodeH
		}
		if p.a1 > along {
			along = p.a1
		}
		if i == 0 || p.x-size(p.w)/2 < minX {
			minX = p.x - size(p.w)/2
		}
		if p.x+size(p.w)/2 > maxX {
			maxX = p.x + size(p.w)/2
		}
	}
	across := maxX - minX
	w, h := across+2*margin, along+2*margin
	ox, oy := margin-minX, margin
	if dir == Right {
		w, h = along+2*margin, across+2*margin
		ox, oy = margin, margin-minX
	}
	d := svg.New(w, h)
	d.Title(clean(title))
	d.Raw(themeStyle)
	for _, p := range ps {
		if p.parent < 0 {
			continue
		}
		q := ps[p.parent]
		x0, y0 := q.x, q.a1
		x1, y1 := p.x, p.a0
		mid := (y0 + y1) / 2
		d.Path(newPath(dir, ox, oy).M(x0, y0).C(x0, mid, x1, mid, x1, y1-arrowLen).String(), "none", "stroke", edgeColor, "stroke-width", "1.5", "class", "e")
		arrow(d, dir, ox, oy, x1, y1, 0, 1)
	}
	var links, text, alt []string
	for _, p := range ps {
		cx, cy := pt(dir, p.x, (p.a0+p.a1)/2)
		cx += ox
		cy += oy
		d.Rect(cx-p.w/2, cy-nodeH/2, p.w, nodeH, 6, p.color)
		d.Text(cx, cy+4.5, svg.Truncate(p.label, fontSize, p.w-2*padX+1), fontSize, svg.Middle, labelColor, 600)
		if p.href != "" {
			links = append(links, ui.Link(p.label, p.href))
		}
		if p.parent >= 0 {
			line := ps[p.parent].label + " → " + p.label
			text = append(text, ui.Text(line))
			alt = append(alt, line)
		}
	}
	if len(ps) == 1 {
		text = append(text, ui.Text(ps[0].label))
		alt = append(alt, ps[0].label)
	}
	head := "Tree"
	if title != "" {
		head += ", " + clean(title)
	}
	return finish(title, d.Image(altJoin(head, alt)), links, text, o)
}
