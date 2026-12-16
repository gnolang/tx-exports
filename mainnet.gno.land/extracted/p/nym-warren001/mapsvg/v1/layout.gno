package mapsvg

import "sort"

// tile is a room placed on the canvas.
type tile struct {
	*Node
	cx, cy int    // centre of the room's cell, in user units
	at     string // "cx cy", shared by the tile's transform and every path through it
}

// plan is the deterministic layout shared by Map and Journey.
type plan struct {
	tiles  []tile
	bySlug map[string]int // slug → index in tiles
	w, h   int            // viewBox size, padding included
}

// newPlan picks the rooms to draw and places them. The first node with a
// given slug or cell wins; nodes beyond MaxCoord are skipped; past MaxNodes
// only those nearest the origin are kept (ties broken by slug). The canvas
// fits the bounding box of what remains plus one cell of padding.
func newPlan(nodes []Node) plan {
	keep := make([]int, 0, len(nodes))
	slugs := make(map[string]bool)
	cells := make(map[int]bool)
	for i := range nodes {
		n := &nodes[i]
		if n.X < -MaxCoord || n.X > MaxCoord || n.Y < -MaxCoord || n.Y > MaxCoord {
			continue
		}
		cell := (n.X+MaxCoord)*(2*MaxCoord+1) + n.Y + MaxCoord
		if slugs[n.Slug] || cells[cell] {
			continue
		}
		slugs[n.Slug], cells[cell] = true, true
		keep = append(keep, i)
	}
	if len(keep) > MaxNodes {
		sort.Sort(nearest{keep, nodes})
		keep = keep[:MaxNodes]
	}

	p := plan{bySlug: make(map[string]int)}
	if len(keep) == 0 {
		return p
	}
	minX, maxX, minY, maxY := nodes[keep[0]].X, nodes[keep[0]].X, nodes[keep[0]].Y, nodes[keep[0]].Y
	for _, i := range keep {
		n := &nodes[i]
		if n.X < minX {
			minX = n.X
		} else if n.X > maxX {
			maxX = n.X
		}
		if n.Y < minY {
			minY = n.Y
		} else if n.Y > maxY {
			maxY = n.Y
		}
	}
	p.w = (maxX - minX + 3) * Cell
	p.h = (maxY - minY + 3) * Cell
	p.tiles = make([]tile, len(keep))
	for k, i := range keep {
		n := &nodes[i]
		cx, cy := (n.X-minX+1)*Cell+Cell/2, (n.Y-minY+1)*Cell+Cell/2
		p.tiles[k] = tile{Node: n, cx: cx, cy: cy, at: num(cx) + " " + num(cy)}
		p.bySlug[n.Slug] = k
	}
	return p
}

// nearest orders node indices by squared distance from the origin, then
// by slug.
type nearest struct {
	idx   []int
	nodes []Node
}

func (s nearest) Len() int      { return len(s.idx) }
func (s nearest) Swap(i, j int) { s.idx[i], s.idx[j] = s.idx[j], s.idx[i] }
func (s nearest) Less(i, j int) bool {
	a, b := &s.nodes[s.idx[i]], &s.nodes[s.idx[j]]
	da, db := a.X*a.X+a.Y*a.Y, b.X*b.X+b.Y*b.Y
	if da != db {
		return da < db
	}
	return a.Slug < b.Slug
}
