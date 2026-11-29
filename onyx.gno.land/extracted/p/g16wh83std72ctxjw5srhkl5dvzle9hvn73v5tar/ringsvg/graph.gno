package ringsvg

import (
	"strconv"
	"strings"
)

// NodeInfo describes one vertex in the circular clearing topology graph.
type NodeInfo struct {
	ID         string // unique vertex identifier (e.g. bech32 address)
	Label      string // display name (falls back to ShortAddr(ID))
	NetPos     int64  // active net position: receivables - payables (ugnot)
	ClearedVol int64  // cumulative cycle-cleared volume touching this node
}

// GraphEdge describes one directed obligation edge in the clearing topology graph.
type GraphEdge struct {
	ID             uint64
	From           string
	To             string
	OriginalAmount int64
	Remaining      int64
	ClearedAmount  int64  // cumulative ugnot reduced by cycle clearing
	Status         string // "active", "cleared", "settled", "pending_debtor"
}

type point struct {
	x int64
	y int64
}

// RenderClearingGraph renders the directed obligation clearing network as a
// gnoweb-ready Markdown inline base64 SVG image.
func RenderClearingGraph(nodes []NodeInfo, edges []GraphEdge, highlightEdgeIDs map[uint64]bool, title string) string {
	alt := "ClearRing Clearing Network"
	if strings.TrimSpace(title) != "" {
		alt = "ClearRing Network: " + Truncate(strings.TrimSpace(title), 48)
	}
	return MarkdownImage(alt, RenderClearingGraphSVG(nodes, edges, highlightEdgeIDs, title))
}

// RenderClearingGraphSVG builds the raw deterministic SVG XML for a circular
// directed multilateral obligation graph using pure integer trigonometry.
func RenderClearingGraphSVG(nodes []NodeInfo, edges []GraphEdge, highlightEdgeIDs map[uint64]bool, title string) string {
	const (
		width    = 680
		height   = 460
		centerX  = int64(340)
		centerY  = int64(250)
		ringRad  = int64(148)
		maxNodes = 12
	)

	safeTitle := XMLEscape(Truncate(strings.TrimSpace(title), 36))
	if safeTitle == "" {
		safeTitle = "Multilateral Clearing Topology"
	}

	var b strings.Builder
	b.Grow(4096)

	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="680" height="460" viewBox="0 0 680 460" role="img" aria-label="ClearRing directed clearing graph">`)
	// Outer card
	b.WriteString(`<rect x="1" y="1" width="678" height="458" rx="14" fill="` + ColorCanvas + `" stroke="` + ColorBorder + `" stroke-width="1.5"/>`)
	// Top header strip
	b.WriteString(`<rect x="1" y="1" width="678" height="46" rx="14" fill="` + ColorSurface + `"/>`)
	b.WriteString(`<line x1="1" y1="47" x2="679" y2="47" stroke="` + ColorBorder + `" stroke-width="1"/>`)
	b.WriteString(`<text x="20" y="30" font-family="system-ui,-apple-system,sans-serif" font-size="14" font-weight="700" fill="` + ColorText + `">` + safeTitle + `</text>`)

	// Legend pills in header right
	b.WriteString(`<circle cx="348" cy="25" r="4" fill="` + ColorEmerald + `"/>`)
	b.WriteString(`<text x="357" y="29" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="10" fill="` + ColorMuted + `">Cycle Cleared</text>`)
	b.WriteString(`<circle cx="452" cy="25" r="4" fill="` + ColorSky + `"/>`)
	b.WriteString(`<text x="461" y="29" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="10" fill="` + ColorMuted + `">Active</text>`)
	b.WriteString(`<circle cx="516" cy="25" r="4" fill="` + ColorAmber + `"/>`)
	b.WriteString(`<text x="525" y="29" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="10" fill="` + ColorMuted + `">Residual</text>`)
	b.WriteString(`<circle cx="590" cy="25" r="4" fill="` + ColorViolet + `"/>`)
	b.WriteString(`<text x="599" y="29" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="10" fill="` + ColorMuted + `">Cash Settled</text>`)

	if len(nodes) == 0 {
		// Clean empty-state card
		b.WriteString(`<circle cx="340" cy="236" r="64" fill="none" stroke="` + ColorBorder + `" stroke-width="2" stroke-dasharray="6 6"/>`)
		b.WriteString(`<text x="340" y="232" text-anchor="middle" font-family="system-ui,-apple-system,sans-serif" font-size="15" font-weight="700" fill="` + ColorText + `">No Obligations Recorded Yet</text>`)
		b.WriteString(`<text x="340" y="254" text-anchor="middle" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="11" fill="` + ColorMuted + `">Acknowledge debts or accept invoices to populate the clearing ring</text>`)
		b.WriteString(`<text x="20" y="444" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="10" fill="` + ColorSubtle + `">0 participants | 0 edges | integer-trig SVG</text>`)
		b.WriteString(`</svg>`)
		return b.String()
	}

	// Cap rendered vertices at maxNodes for visual clarity while noting overflow.
	visibleNodes := nodes
	hiddenNodes := 0
	if len(nodes) > maxNodes {
		visibleNodes = nodes[:maxNodes]
		hiddenNodes = len(nodes) - maxNodes
	}

	nodeRadius := int64(32)
	if len(visibleNodes) > 6 {
		nodeRadius = 26
	}

	// Subtle guide ring behind topology
	b.WriteString(`<circle cx="` + i64(centerX) + `" cy="` + i64(centerY) + `" r="` + i64(ringRad) + `" fill="none" stroke="` + ColorBorder + `" stroke-width="1" stroke-dasharray="3 6" stroke-opacity="0.6"/>`)

	// Compute deterministic circular coordinates starting at -90 deg (12 o'clock).
	pos := make(map[string]point, len(visibleNodes))
	nCount := len(visibleNodes)
	for i, nd := range visibleNodes {
		var px, py int64
		if nCount == 1 {
			px = centerX
			py = centerY
		} else {
			deg := -90 + (360*i)/nCount
			px = centerX + (ringRad*Cos1000(deg))/1000
			py = centerY + (ringRad*Sin1000(deg))/1000
		}
		pos[nd.ID] = point{x: px, y: py}
	}

	// Track parallel edges per directed (From->To) pair so curves fan cleanly without overlap.
	pairSeen := make(map[string]int)
	renderedEdges := 0
	clearedEdgesCount := 0
	activeEdgesCount := 0

	for _, e := range edges {
		if e.Status == "cancelled" || e.Status == "pending_debtor" {
			continue
		}
		pFrom, okA := pos[e.From]
		pTo, okB := pos[e.To]
		if !okA || !okB || e.From == e.To {
			continue
		}

		pk := e.From + "->" + e.To
		pIdx := pairSeen[pk]
		pairSeen[pk] = pIdx + 1

		dx := pTo.x - pFrom.x
		dy := pTo.y - pFrom.y
		dist := ISqrt(dx*dx + dy*dy)
		if dist < 2*nodeRadius+12 {
			continue
		}

		// Unit direction scaled by 1000, and right-hand normal (-dy, dx) scaled by 1000.
		ux := (dx * 1000) / dist
		uy := (dy * 1000) / dist
		nx := -uy
		ny := ux

		// Trim start/end cleanly to node boundaries.
		startOff := nodeRadius + 4
		endOff := nodeRadius + 7
		x1 := pFrom.x + (ux*startOff)/1000
		y1 := pFrom.y + (uy*startOff)/1000
		x2 := pTo.x - (ux*endOff)/1000
		y2 := pTo.y - (uy*endOff)/1000

		// Bow outward to right-hand side so A->B and B->A never collide.
		curve := int64(28 + pIdx*24)
		midX := (x1 + x2) / 2
		midY := (y1 + y2) / 2
		cx := midX + (nx*curve)/1000
		cy := midY + (ny*curve)/1000

		// Determine visual style based on highlight / cleared / partial residual / active / settled.
		isHighlighted := highlightEdgeIDs != nil && highlightEdgeIDs[e.ID]
		strokeColor := ColorSky
		dashAttr := ""
		strokeWidth := "2"
		opacityAttr := ""
		labelText := FormatCompactUGNOT(e.Remaining)
		glow := false

		switch {
		case e.Status == "cleared" || (e.Remaining == 0 && e.ClearedAmount > 0):
			strokeColor = ColorEmerald
			dashAttr = ` stroke-dasharray="6 4"`
			strokeWidth = "2.5"
			glow = true
			amtShow := e.ClearedAmount
			if amtShow <= 0 {
				amtShow = e.OriginalAmount
			}
			labelText = FormatCompactUGNOT(amtShow) + " ✓"
			clearedEdgesCount++
		case e.Status == "settled":
			strokeColor = ColorViolet
			strokeWidth = "1.75"
			opacityAttr = ` stroke-opacity="0.72"`
			amtShow := e.OriginalAmount
			if e.ClearedAmount > 0 && e.OriginalAmount > e.ClearedAmount {
				amtShow = e.OriginalAmount - e.ClearedAmount
			}
			labelText = FormatCompactUGNOT(amtShow) + " $"
		case e.ClearedAmount > 0 && e.Remaining > 0:
			// Partially reduced by a clearing cycle, residual still active!
			strokeColor = ColorAmber
			strokeWidth = "2.5"
			if isHighlighted {
				glow = true
			}
			labelText = FormatCompactUGNOT(e.Remaining) + " rem"
			activeEdgesCount++
		default:
			strokeColor = ColorSky
			strokeWidth = "2.25"
			if isHighlighted {
				strokeColor = ColorEmerald
				dashAttr = ` stroke-dasharray="6 4"`
				glow = true
			}
			labelText = FormatCompactUGNOT(e.Remaining)
			activeEdgesCount++
		}

		pathD := "M " + i64(x1) + " " + i64(y1) + " Q " + i64(cx) + " " + i64(cy) + " " + i64(x2) + " " + i64(y2)
		if glow {
			glowCol := strokeColor
			if e.ClearedAmount > 0 && e.Remaining > 0 {
				glowCol = ColorEmerald
			}
			b.WriteString(`<path d="` + pathD + `" fill="none" stroke="` + glowCol + `" stroke-width="7" stroke-opacity="0.20" stroke-linecap="round"/>`)
		}
		b.WriteString(`<path d="` + pathD + `" fill="none" stroke="` + strokeColor + `" stroke-width="` + strokeWidth + `"` + dashAttr + opacityAttr + ` stroke-linecap="round"/>`)

		// Draw crisp integer-coordinate polygon arrowhead aligned to quadratic Bezier end tangent (P2 - C).
		tx := x2 - cx
		ty := y2 - cy
		tLen := ISqrt(tx*tx + ty*ty)
		if tLen > 0 {
			tux := (tx * 1000) / tLen
			tuy := (ty * 1000) / tLen
			// Base center 9px behind tip, wings +-4px perpendicular.
			bx := x2 - (tux*9)/1000
			by := y2 - (tuy*9)/1000
			wx := (-tuy * 4) / 1000
			wy := (tux * 4) / 1000
			ax1, ay1 := bx+wx, by+wy
			ax2, ay2 := bx-wx, by-wy
			b.WriteString(`<polygon points="` + i64(x2) + `,` + i64(y2) + ` ` + i64(ax1) + `,` + i64(ay1) + ` ` + i64(ax2) + `,` + i64(ay2) + `" fill="` + strokeColor + `"/>`)
		}

		// Pill label at exact quadratic Bezier midpoint (0.25*P0 + 0.5*C + 0.25*P2).
		lx := (x1 + 2*cx + x2) / 4
		ly := (y1 + 2*cy + y2) / 4
		safeLbl := XMLEscape(labelText)
		pillW := int64(len(labelText)*6 + 14)
		if pillW < 46 {
			pillW = 46
		}
		b.WriteString(`<rect x="` + i64(lx-pillW/2) + `" y="` + i64(ly-9) + `" width="` + i64(pillW) + `" height="18" rx="9" fill="` + ColorCanvas + `" stroke="` + strokeColor + `" stroke-width="1"/>`)
		b.WriteString(`<text x="` + i64(lx) + `" y="` + i64(ly+3) + `" text-anchor="middle" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="9" font-weight="700" fill="` + strokeColor + `">` + safeLbl + `</text>`)

		renderedEdges++
	}

	// Render vertex badges on top of edges so labels are crystal-clear.
	for _, nd := range visibleNodes {
		p := pos[nd.ID]
		ringCol := ColorViolet
		netCol := ColorMuted
		if nd.NetPos > 0 {
			ringCol = ColorEmerald
			netCol = ColorEmerald
		} else if nd.NetPos < 0 {
			ringCol = ColorAmber
			netCol = ColorAmber
		}

		dispName := strings.TrimSpace(nd.Label)
		if dispName == "" {
			dispName = ShortAddr(nd.ID)
		}
		dispName = Truncate(dispName, 10)
		safeName := XMLEscape(dispName)

		netText := "0"
		if nd.NetPos > 0 {
			netText = "+" + FormatCompactUGNOT(nd.NetPos)
		} else if nd.NetPos < 0 {
			netText = FormatCompactUGNOT(nd.NetPos)
		}
		safeNet := XMLEscape(Truncate(netText, 11))

		// Subtle outer aura + dark circular badge
		b.WriteString(`<circle cx="` + i64(p.x) + `" cy="` + i64(p.y) + `" r="` + i64(nodeRadius+3) + `" fill="` + ringCol + `" fill-opacity="0.14"/>`)
		b.WriteString(`<circle cx="` + i64(p.x) + `" cy="` + i64(p.y) + `" r="` + i64(nodeRadius) + `" fill="` + ColorSurface + `" stroke="` + ringCol + `" stroke-width="2.2"/>`)
		b.WriteString(`<text x="` + i64(p.x) + `" y="` + i64(p.y-2) + `" text-anchor="middle" font-family="system-ui,-apple-system,sans-serif" font-size="11" font-weight="700" fill="` + ColorText + `">` + safeName + `</text>`)
		b.WriteString(`<text x="` + i64(p.x) + `" y="` + i64(p.y+12) + `" text-anchor="middle" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="9" font-weight="600" fill="` + netCol + `">` + safeNet + `</text>`)
	}

	// Footer metadata bar
	b.WriteString(`<line x1="1" y1="426" x2="679" y2="426" stroke="` + ColorBorder + `" stroke-width="1"/>`)
	footerLeft := strconv.Itoa(len(nodes)) + " participants | " + strconv.Itoa(renderedEdges) + " edges (" + strconv.Itoa(clearedEdgesCount) + " cleared, " + strconv.Itoa(activeEdgesCount) + " active)"
	if hiddenNodes > 0 {
		footerLeft += " | +" + strconv.Itoa(hiddenNodes) + " more"
	}
	b.WriteString(`<text x="20" y="446" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="10" fill="` + ColorMuted + `">` + XMLEscape(footerLeft) + `</text>`)
	b.WriteString(`<text x="660" y="446" text-anchor="end" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="10" fill="` + ColorSubtle + `">Node ring: green=net creditor, amber=net debtor, violet=balanced</text>`)
	b.WriteString(`</svg>`)

	return b.String()
}

func i64(v int64) string {
	return strconv.FormatInt(v, 10)
}
