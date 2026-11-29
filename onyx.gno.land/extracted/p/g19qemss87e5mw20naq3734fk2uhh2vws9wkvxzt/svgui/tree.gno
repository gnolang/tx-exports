package svgui

import (
	"strconv"
	"strings"
)

const maxTreeNodesRender = 24

// TreeNode describes a single capability node inside a vault's hierarchical
// delegation tree for SVG visualization.
type TreeNode struct {
	ID          uint64
	ParentID    uint64 // 0 means direct child of the Vault root
	Depth       int    // 1 = root grant, 2 = sub-agent, 3 = worker, ...
	Label       string
	Grantee     string
	Status      string // ACTIVE, THROTTLED, REVOKED, FROZEN, EXPIRED
	MaxPerTx    int64
	BucketRem   int64
	BucketCap   int64
	Spent       int64
	Allowance   int64
	TargetRealm string
}

type nodeBox struct {
	node TreeNode
	x    int
	y    int
}

// RenderDelegationTree renders a deterministic, hierarchical SVG org-chart of a
// Ward vault and its capability delegation tree. Edges are color-coded by live
// status (Emerald=ACTIVE, Amber=THROTTLED, Red/Dashed=REVOKED or FROZEN).
func RenderDelegationTree(vaultLabel string, vaultBalance int64, frozen bool, nodes []TreeNode) string {
	const (
		cardW    = 204
		cardH    = 82
		hGap     = 22
		vGap     = 42
		padX     = 24
		padY     = 22
		rootW    = 280
		rootH    = 66
		minWidth = 680
	)

	truncated := 0
	visible := nodes
	if len(visible) > maxTreeNodesRender {
		truncated = len(visible) - maxTreeNodesRender
		visible = visible[:maxTreeNodesRender]
	}

	// Group nodes by Depth (1..8) using deterministic slice buckets (no Go maps).
	maxDepth := 0
	var levels [9][]TreeNode
	for _, n := range visible {
		d := n.Depth
		if d < 1 {
			d = 1
		}
		if d > 8 {
			d = 8
		}
		levels[d] = append(levels[d], n)
		if d > maxDepth {
			maxDepth = d
		}
	}

	maxCols := 1
	for d := 1; d <= maxDepth; d++ {
		if len(levels[d]) > maxCols {
			maxCols = len(levels[d])
		}
	}

	width := padX*2 + maxCols*cardW + (maxCols-1)*hGap
	if width < minWidth {
		width = minWidth
	}

	height := padY + rootH + 28
	if maxDepth > 0 {
		height = padY + rootH + vGap + maxDepth*(cardH+vGap) + 24
	} else {
		height = 170
	}

	rootX := (width - rootW) / 2
	rootY := padY

	// Compute deterministic coordinates for every visible capability node.
	boxes := make([]nodeBox, 0, len(visible))
	for d := 1; d <= maxDepth; d++ {
		row := levels[d]
		if len(row) == 0 {
			continue
		}
		rowW := len(row)*cardW + (len(row)-1)*hGap
		startX := (width - rowW) / 2
		y := rootY + rootH + vGap + (d-1)*(cardH+vGap)
		for i, n := range row {
			boxes = append(boxes, nodeBox{
				node: n,
				x:    startX + i*(cardW+hGap),
				y:    y,
			})
		}
	}

	var b strings.Builder
	b.Grow(2048 + len(boxes)*600)

	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="` + strconv.Itoa(width) + `" height="` + strconv.Itoa(height) + `" viewBox="0 0 ` + strconv.Itoa(width) + ` ` + strconv.Itoa(height) + `" role="img" aria-label="Capability delegation tree">`)
	b.WriteString(`<rect x="1" y="1" width="` + strconv.Itoa(width-2) + `" height="` + strconv.Itoa(height-2) + `" rx="12" fill="` + ColorCanvas + `" stroke="` + ColorBorder + `" stroke-width="1.5"/>`)

	// Legend in top-right corner
	b.WriteString(`<text x="` + strconv.Itoa(width-18) + `" y="18" text-anchor="end" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="9" fill="` + ColorMuted + `">WARD OCAP DELEGATION TREE</text>`)

	// 1. Draw orthogonal edges first so cards cleanly sit on top.
	rootCenterX := rootX + rootW/2
	rootBottomY := rootY + rootH
	for _, bx := range boxes {
		px := rootCenterX
		py := rootBottomY
		if bx.node.ParentID != 0 {
			for _, cand := range boxes {
				if cand.node.ID == bx.node.ParentID {
					px = cand.x + cardW/2
					py = cand.y + cardH
					break
				}
			}
		}
		cx := bx.x + cardW/2
		cy := bx.y
		midY := (py + cy) / 2

		edgeFg, _ := statusColors(bx.node.Status)
		dash := ""
		upper := strings.ToUpper(bx.node.Status)
		if upper == "REVOKED" || upper == "FROZEN" || upper == "EXPIRED" {
			dash = ` stroke-dasharray="5,4"`
		}
		b.WriteString(`<path d="M ` + strconv.Itoa(px) + ` ` + strconv.Itoa(py) + ` V ` + strconv.Itoa(midY) + ` H ` + strconv.Itoa(cx) + ` V ` + strconv.Itoa(cy) + `" fill="none" stroke="` + edgeFg + `" stroke-width="2"` + dash + `/>`)
		b.WriteString(`<circle cx="` + strconv.Itoa(cx) + `" cy="` + strconv.Itoa(cy) + `" r="3" fill="` + edgeFg + `"/>`)
	}

	// 2. Draw Vault Root Node.
	rootStatus := "ACTIVE"
	if frozen {
		rootStatus = "FROZEN"
	}
	rootFg, rootBg := statusColors(rootStatus)
	b.WriteString(`<rect x="` + strconv.Itoa(rootX) + `" y="` + strconv.Itoa(rootY) + `" width="` + strconv.Itoa(rootW) + `" height="` + strconv.Itoa(rootH) + `" rx="10" fill="` + ColorSurface + `" stroke="` + rootFg + `" stroke-width="2"/>`)
	b.WriteString(`<text x="` + strconv.Itoa(rootX+14) + `" y="` + strconv.Itoa(rootY+24) + `" font-family="system-ui,-apple-system,sans-serif" font-size="13" font-weight="700" fill="` + ColorText + `">VAULT: ` + XMLEscape(Truncate(vaultLabel, 20)) + `</text>`)
	b.WriteString(`<rect x="` + strconv.Itoa(rootX+rootW-76) + `" y="` + strconv.Itoa(rootY+10) + `" width="64" height="19" rx="9" fill="` + rootBg + `" stroke="` + rootFg + `" stroke-width="1"/>`)
	b.WriteString(`<text x="` + strconv.Itoa(rootX+rootW-44) + `" y="` + strconv.Itoa(rootY+23) + `" text-anchor="middle" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="9" font-weight="700" fill="` + rootFg + `">` + rootStatus + `</text>`)
	b.WriteString(`<text x="` + strconv.Itoa(rootX+14) + `" y="` + strconv.Itoa(rootY+48) + `" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="11" fill="` + ColorCyan + `">Treasury Balance: ` + XMLEscape(FormatUGNOT(vaultBalance)) + `</text>`)

	if len(boxes) == 0 {
		b.WriteString(`<text x="` + strconv.Itoa(width/2) + `" y="` + strconv.Itoa(rootY+rootH+44) + `" text-anchor="middle" font-family="system-ui,-apple-system,sans-serif" font-size="12" fill="` + ColorMuted + `">No delegated capabilities yet — issue a root Grant below.</text>`)
	}

	// 3. Draw Capability Cards.
	for _, bx := range boxes {
		n := bx.node
		fg, bg := statusColors(n.Status)
		remPct := clampPct(n.BucketRem, n.BucketCap)
		barFill := (remPct * (cardW - 24)) / 100

		b.WriteString(`<rect x="` + strconv.Itoa(bx.x) + `" y="` + strconv.Itoa(bx.y) + `" width="` + strconv.Itoa(cardW) + `" height="` + strconv.Itoa(cardH) + `" rx="9" fill="` + ColorSurface + `" stroke="` + fg + `" stroke-width="1.5"/>`)

		// Title + Cap ID
		title := "#" + strconv.FormatUint(n.ID, 10) + " " + Truncate(n.Label, 14)
		b.WriteString(`<text x="` + strconv.Itoa(bx.x+10) + `" y="` + strconv.Itoa(bx.y+20) + `" font-family="system-ui,-apple-system,sans-serif" font-size="11" font-weight="700" fill="` + ColorText + `">` + XMLEscape(title) + `</text>`)

		// Compact status pill
		stShort := Truncate(strings.ToUpper(n.Status), 9)
		b.WriteString(`<rect x="` + strconv.Itoa(bx.x+cardW-68) + `" y="` + strconv.Itoa(bx.y+8) + `" width="58" height="16" rx="8" fill="` + bg + `" stroke="` + fg + `" stroke-width="0.9"/>`)
		b.WriteString(`<text x="` + strconv.Itoa(bx.x+cardW-39) + `" y="` + strconv.Itoa(bx.y+19) + `" text-anchor="middle" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="8" font-weight="700" fill="` + fg + `">` + XMLEscape(stShort) + `</text>`)

		// Grantee + scope line
		scope := "native"
		if n.TargetRealm == "*" {
			scope = "any-realm"
		} else if n.TargetRealm != "" {
			// Show tail segment of realm path
			idx := strings.LastIndex(n.TargetRealm, "/")
			if idx >= 0 && idx+1 < len(n.TargetRealm) {
				scope = "r/" + n.TargetRealm[idx+1:]
			} else {
				scope = n.TargetRealm
			}
		}
		b.WriteString(`<text x="` + strconv.Itoa(bx.x+10) + `" y="` + strconv.Itoa(bx.y+37) + `" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="9" fill="` + ColorMuted + `">` + XMLEscape(ShortAddr(n.Grantee)+" | "+Truncate(scope, 14)) + `</text>`)

		// Caps readout
		capLine := "Tx:" + FormatUGNOT(n.MaxPerTx) + " | Bkt:" + strconv.FormatInt(remPct, 10) + "%"
		b.WriteString(`<text x="` + strconv.Itoa(bx.x+10) + `" y="` + strconv.Itoa(bx.y+54) + `" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="9" fill="` + ColorText + `">` + XMLEscape(Truncate(capLine, 30)) + `</text>`)

		// Mini bucket progress bar
		b.WriteString(`<rect x="` + strconv.Itoa(bx.x+10) + `" y="` + strconv.Itoa(bx.y+64) + `" width="` + strconv.Itoa(cardW-24) + `" height="6" rx="3" fill="` + ColorCanvas + `"/>`)
		if barFill > 0 {
			b.WriteString(`<rect x="` + strconv.Itoa(bx.x+10) + `" y="` + strconv.Itoa(bx.y+64) + `" width="` + strconv.FormatInt(barFill, 10) + `" height="6" rx="3" fill="` + fg + `"/>`)
		}
	}

	// Footer legend / truncation note
	footY := height - 10
	legend := "EMERALD=ACTIVE  AMBER=THROTTLED  RED/DASHED=REVOKED OR FROZEN"
	if truncated > 0 {
		legend = legend + "  (+" + strconv.Itoa(truncated) + " more caps in table)"
	}
	b.WriteString(`<text x="18" y="` + strconv.Itoa(footY) + `" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="9" fill="` + ColorSubtle + `">` + XMLEscape(legend) + `</text>`)

	b.WriteString(`</svg>`)
	return b.String()
}
