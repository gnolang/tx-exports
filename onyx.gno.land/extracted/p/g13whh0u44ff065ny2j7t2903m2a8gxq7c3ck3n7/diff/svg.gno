package diff

import (
	"strconv"
	"strings"
)

// LineageNode describes one specification or revision node in a lineage DAG.
type LineageNode struct {
	ID        string
	Label     string
	Subtitle  string
	Column    int  // 0 = upstream cited, 1 = active spec, 2 = downstream / target
	Highlight bool // true for the focused specification
}

// LineageEdge connects two LineageNode IDs with an optional provenance label
// (e.g. "500 bps citation" or "v1 -> v2 cross(cur)").
type LineageEdge struct {
	FromID string
	ToID   string
	Label  string
}

// RenderLineageSVG generates a deterministic, zero-script, pure-Gno SVG
// lineage & citation DAG suitable for both gnoweb data:image/svg+xml images
// and direct vm/qeval rendering in web frontends.
func RenderLineageSVG(title string, nodes []LineageNode, edges []LineageEdge) string {
	const (
		width  = 720
		boxW   = 186
		boxH   = 54
		padX   = 28
		colGap = 52
		topY   = 56
		rowGap = 76
	)

	// Assign coordinates per column (0, 1, 2).
	colCount := [3]int{0, 0, 0}
	type coord struct {
		x, y int
	}
	pos := make(map[string]coord, len(nodes))
	maxRows := 1
	for _, n := range nodes {
		col := n.Column
		if col < 0 {
			col = 0
		}
		if col > 2 {
			col = 2
		}
		row := colCount[col]
		colCount[col]++
		if colCount[col] > maxRows {
			maxRows = colCount[col]
		}
		x := padX + col*(boxW+colGap)
		y := topY + row*rowGap
		pos[n.ID] = coord{x: x, y: y}
	}

	height := topY + maxRows*rowGap + 24
	if height < 190 {
		height = 190
	}

	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 `)
	b.WriteString(strconv.Itoa(width))
	b.WriteString(` `)
	b.WriteString(strconv.Itoa(height))
	b.WriteString(`" width="`)
	b.WriteString(strconv.Itoa(width))
	b.WriteString(`" height="`)
	b.WriteString(strconv.Itoa(height))
	b.WriteString(`">`)

	// Archival paper background & subtle editorial framing.
	b.WriteString(`<defs><marker id="arr" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="6" markerHeight="6" orient="auto-start-reverse"><path d="M 0 1 L 10 5 L 0 9 z" fill="#78716C"/></marker></defs>`)
	b.WriteString(`<rect x="0" y="0" width="`)
	b.WriteString(strconv.Itoa(width))
	b.WriteString(`" height="`)
	b.WriteString(strconv.Itoa(height))
	b.WriteString(`" rx="6" fill="#FAF8F5" stroke="#D6D3CD" stroke-width="1"/>`)

	// Header bar.
	b.WriteString(`<text x="28" y="30" font-family="ui-monospace, SFMono-Regular, Menlo, monospace" font-size="13" font-weight="700" fill="#141413">`)
	b.WriteString(escapeXML(title))
	b.WriteString(`</text>`)
	b.WriteString(`<line x1="28" y1="40" x2="692" y2="40" stroke="#E7E4DD" stroke-width="1"/>`)

	// Draw edges first so nodes sit cleanly on top.
	for _, e := range edges {
		from, ok1 := pos[e.FromID]
		to, ok2 := pos[e.ToID]
		if !ok1 || !ok2 {
			continue
		}
		x1 := from.x + boxW
		y1 := from.y + boxH/2
		x2 := to.x - 4
		y2 := to.y + boxH/2
		if from.x == to.x {
			x1 = from.x + boxW/2
			y1 = from.y + boxH
			x2 = to.x + boxW/2
			y2 = to.y - 4
		}
		midX := (x1 + x2) / 2
		midY := (y1 + y2) / 2

		b.WriteString(`<path d="M `)
		b.WriteString(strconv.Itoa(x1))
		b.WriteString(` `)
		b.WriteString(strconv.Itoa(y1))
		b.WriteString(` C `)
		b.WriteString(strconv.Itoa(midX))
		b.WriteString(` `)
		b.WriteString(strconv.Itoa(y1))
		b.WriteString(`, `)
		b.WriteString(strconv.Itoa(midX))
		b.WriteString(` `)
		b.WriteString(strconv.Itoa(y2))
		b.WriteString(`, `)
		b.WriteString(strconv.Itoa(x2))
		b.WriteString(` `)
		b.WriteString(strconv.Itoa(y2))
		b.WriteString(`" fill="none" stroke="#78716C" stroke-width="1.5" marker-end="url(#arr)"/>`)

		if e.Label != "" {
			b.WriteString(`<text x="`)
			b.WriteString(strconv.Itoa(midX))
			b.WriteString(`" y="`)
			b.WriteString(strconv.Itoa(midY - 6))
			b.WriteString(`" text-anchor="middle" font-family="ui-monospace, monospace" font-size="10" fill="#57534E">`)
			b.WriteString(escapeXML(e.Label))
			b.WriteString(`</text>`)
		}
	}

	// Draw nodes.
	for _, n := range nodes {
		c, ok := pos[n.ID]
		if !ok {
			continue
		}
		fill := "#FFFFFF"
		stroke := "#A8A29E"
		strokeW := "1.2"
		accent := "#57534E"
		if n.Highlight {
			fill = "#FFF7F5"
			stroke = "#C83E2B"
			strokeW = "2"
			accent = "#C83E2B"
		} else if n.Column == 2 {
			fill = "#F2FAF5"
			stroke = "#166534"
			accent = "#166534"
		}

		b.WriteString(`<rect x="`)
		b.WriteString(strconv.Itoa(c.x))
		b.WriteString(`" y="`)
		b.WriteString(strconv.Itoa(c.y))
		b.WriteString(`" width="`)
		b.WriteString(strconv.Itoa(boxW))
		b.WriteString(`" height="`)
		b.WriteString(strconv.Itoa(boxH))
		b.WriteString(`" rx="4" fill="`)
		b.WriteString(fill)
		b.WriteString(`" stroke="`)
		b.WriteString(stroke)
		b.WriteString(`" stroke-width="`)
		b.WriteString(strokeW)
		b.WriteString(`"/>`)

		b.WriteString(`<text x="`)
		b.WriteString(strconv.Itoa(c.x + 12))
		b.WriteString(`" y="`)
		b.WriteString(strconv.Itoa(c.y + 22))
		b.WriteString(`" font-family="ui-monospace, monospace" font-size="12" font-weight="700" fill="#141413">`)
		b.WriteString(escapeXML(truncateLabel(n.Label, 22)))
		b.WriteString(`</text>`)

		b.WriteString(`<text x="`)
		b.WriteString(strconv.Itoa(c.x + 12))
		b.WriteString(`" y="`)
		b.WriteString(strconv.Itoa(c.y + 40))
		b.WriteString(`" font-family="ui-monospace, monospace" font-size="10" fill="`)
		b.WriteString(accent)
		b.WriteString(`">`)
		b.WriteString(escapeXML(truncateLabel(n.Subtitle, 26)))
		b.WriteString(`</text>`)
	}

	b.WriteString(`</svg>`)
	return b.String()
}

func escapeXML(s string) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		switch s[i] {
		case '&':
			b.WriteString("&amp;")
		case '<':
			b.WriteString("&lt;")
		case '>':
			b.WriteString("&gt;")
		case '"':
			b.WriteString("&quot;")
		case '\'':
			b.WriteString("&#39;")
		default:
			b.WriteByte(s[i])
		}
	}
	return b.String()
}

func truncateLabel(s string, max int) string {
	if len(s) <= max {
		return s
	}
	if max <= 3 {
		return s[:max]
	}
	return s[:max-3] + "..."
}
