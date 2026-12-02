package cartograph

import (
	"encoding/base64"
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

const maxDisplayedBranches = 6

// RenderDependencySVG renders a high-contrast dark-mode SVG diagram showing
// upstream imports on the left, the center target node with its risk badge,
// and downstream dependents (blast radius) on the right.
func RenderDependencySVG(center Node, imports []string, dependents []string) string {
	leftItems, leftExtra := truncateItems(imports, maxDisplayedBranches)
	rightItems, rightExtra := truncateItems(dependents, maxDisplayedBranches)

	rows := len(leftItems)
	if len(rightItems) > rows {
		rows = len(rightItems)
	}
	if leftExtra > 0 && len(leftItems)+1 > rows {
		rows = len(leftItems) + 1
	}
	if rightExtra > 0 && len(rightItems)+1 > rows {
		rows = len(rightItems) + 1
	}
	if rows < 2 {
		rows = 2
	}

	width := 920
	height := 120 + rows*48
	if height < 280 {
		height = 280
	}

	score, badge := RiskScore(center)
	accent := badgeColor(badge)
	centerY := height/2 - 48
	centerX := 335
	centerW := 250
	centerH := 104

	var sb strings.Builder
	sb.WriteString(ufmt.Sprintf(
		`<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" viewBox="0 0 %d %d">`,
		width, height, width, height,
	))
	sb.WriteString(`<defs>`)
	sb.WriteString(`<marker id="arrow" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="6" markerHeight="6" orient="auto-start-reverse">`)
	sb.WriteString(`<path d="M 0 1 L 10 5 L 0 9 z" fill="#6e7681"/>`)
	sb.WriteString(`</marker>`)
	sb.WriteString(`</defs>`)

	// Dark-mode canvas & header
	sb.WriteString(ufmt.Sprintf(`<rect x="0" y="0" width="%d" height="%d" rx="12" fill="#0d1117" stroke="#30363d" stroke-width="1.5"/>`, width, height))
	sb.WriteString(ufmt.Sprintf(`<rect x="0" y="0" width="%d" height="40" rx="12" fill="#161b22"/>`, width))
	sb.WriteString(ufmt.Sprintf(`<line x1="0" y1="40" x2="%d" y2="40" stroke="#30363d" stroke-width="1"/>`, width))
	sb.WriteString(`<text x="18" y="25" fill="#e6edf3" font-family="monospace" font-size="13" font-weight="bold">CARTOGRAPH DEPENDENCY ATLAS</text>`)
	sb.WriteString(ufmt.Sprintf(`<text x="%d" y="25" text-anchor="end" fill="%s" font-family="monospace" font-size="12" font-weight="bold">%s (SCORE %d)</text>`, width-18, accent, escapeXML(badge), score))

	// Column titles
	sb.WriteString(`<text x="28" y="64" fill="#8b949e" font-family="monospace" font-size="11">UPSTREAM IMPORTS</text>`)
	sb.WriteString(ufmt.Sprintf(`<text x="%d" y="64" fill="#8b949e" font-family="monospace" font-size="11">BLAST RADIUS (DEPENDENTS)</text>`, 670))

	// Draw upstream import nodes and edges into center
	if len(leftItems) == 0 {
		sb.WriteString(`<rect x="24" y="88" width="230" height="36" rx="6" fill="#161b22" stroke="#30363d" stroke-dasharray="4 3"/>`)
		sb.WriteString(`<text x="139" y="110" text-anchor="middle" fill="#6e7681" font-family="monospace" font-size="11">No external imports</text>`)
	} else {
		startY := 82
		for i, imp := range leftItems {
			y := startY + i*44
			midY := y + 17
			sb.WriteString(ufmt.Sprintf(
				`<path d="M 254 %d C 295 %d, 295 %d, %d %d" fill="none" stroke="#58a6ff" stroke-opacity="0.65" stroke-width="1.5" marker-end="url(#arrow)"/>`,
				midY, midY, centerY+centerH/2, centerX-2, centerY+centerH/2,
			))
			sb.WriteString(ufmt.Sprintf(`<rect x="24" y="%d" width="230" height="34" rx="6" fill="#161b22" stroke="#30363d"/>`, y))
			sb.WriteString(ufmt.Sprintf(`<text x="34" y="%d" fill="#c9d1d9" font-family="monospace" font-size="11">%s</text>`, y+21, escapeXML(compactPath(imp, 30))))
		}
		if leftExtra > 0 {
			y := startY + len(leftItems)*44
			sb.WriteString(ufmt.Sprintf(`<text x="28" y="%d" fill="#8b949e" font-family="monospace" font-size="11">+%d more imports</text>`, y+16, leftExtra))
		}
	}

	// Draw downstream dependent nodes and edges out of center
	if len(rightItems) == 0 {
		sb.WriteString(`<rect x="666" y="88" width="230" height="36" rx="6" fill="#161b22" stroke="#30363d" stroke-dasharray="4 3"/>`)
		sb.WriteString(`<text x="781" y="110" text-anchor="middle" fill="#6e7681" font-family="monospace" font-size="11">No downstream dependents</text>`)
	} else {
		startY := 82
		for i, dep := range rightItems {
			y := startY + i*44
			midY := y + 17
			sb.WriteString(ufmt.Sprintf(
				`<path d="M %d %d C 625 %d, 625 %d, 664 %d" fill="none" stroke="%s" stroke-opacity="0.7" stroke-width="1.5" marker-end="url(#arrow)"/>`,
				centerX+centerW, centerY+centerH/2, centerY+centerH/2, midY, midY, accent,
			))
			sb.WriteString(ufmt.Sprintf(`<rect x="666" y="%d" width="230" height="34" rx="6" fill="#161b22" stroke="#30363d"/>`, y))
			sb.WriteString(ufmt.Sprintf(`<text x="676" y="%d" fill="#c9d1d9" font-family="monospace" font-size="11">%s</text>`, y+21, escapeXML(compactPath(dep, 30))))
		}
		if rightExtra > 0 {
			y := startY + len(rightItems)*44
			sb.WriteString(ufmt.Sprintf(`<text x="670" y="%d" fill="#8b949e" font-family="monospace" font-size="11">+%d more dependents</text>`, y+16, rightExtra))
		}
	}

	// Center target node card
	sb.WriteString(ufmt.Sprintf(`<rect x="%d" y="%d" width="%d" height="%d" rx="10" fill="#161b22" stroke="%s" stroke-width="2"/>`, centerX, centerY, centerW, centerH, accent))
	sb.WriteString(ufmt.Sprintf(`<text x="%d" y="%d" fill="%s" font-family="monospace" font-size="11" font-weight="bold">%s</text>`, centerX+14, centerY+22, accent, escapeXML(strings.ToUpper(center.Kind))))
	sb.WriteString(ufmt.Sprintf(`<text x="%d" y="%d" fill="#f0f6fc" font-family="monospace" font-size="12" font-weight="bold">%s</text>`, centerX+14, centerY+44, escapeXML(compactPath(center.Path, 29))))
	sb.WriteString(ufmt.Sprintf(`<text x="%d" y="%d" fill="#8b949e" font-family="monospace" font-size="11">exports:%d  crossing:%d</text>`, centerX+14, centerY+68, center.ExportsCount, center.CrossingCount))
	sb.WriteString(ufmt.Sprintf(`<text x="%d" y="%d" fill="#8b949e" font-family="monospace" font-size="11">banker:%t  render:%t</text>`, centerX+14, centerY+86, center.UsesBanker, center.HasRender))

	sb.WriteString(`</svg>`)
	return sb.String()
}

// RenderDataURI wraps a raw SVG XML string in a base64 Markdown image suitable
// for gnoweb rendering (matching gno.land/p/nt/svg/v0 conventions).
func RenderDataURI(alt, svgXML string) string {
	encoded := base64.StdEncoding.EncodeToString([]byte(svgXML))
	return ufmt.Sprintf("![%s](data:image/svg+xml;base64,%s)", escapeMarkdownAlt(alt), encoded)
}

// RenderDependencyMarkdown generates the SVG dependency diagram and wraps it
// as a gnoweb-compatible base64 SVG Markdown image.
func RenderDependencyMarkdown(center Node, imports []string, dependents []string) string {
	svgXML := RenderDependencySVG(center, imports, dependents)
	return RenderDataURI("Dependency graph for "+center.Path, svgXML)
}

func badgeColor(badge string) string {
	switch badge {
	case BadgeTreasuryCritical:
		return "#f85149"
	case BadgeStateful:
		return "#d29922"
	case BadgeReadOnly:
		return "#58a6ff"
	default:
		return "#3fb950"
	}
}

func truncateItems(items []string, max int) ([]string, int) {
	if len(items) <= max {
		return items, 0
	}
	return items[:max], len(items) - max
}

func compactPath(path string, maxLen int) string {
	clean := strings.TrimPrefix(path, "gno.land/")
	if len(clean) <= maxLen {
		return clean
	}
	if maxLen <= 3 {
		return clean[:maxLen]
	}
	return "..." + clean[len(clean)-(maxLen-3):]
}

func escapeXML(s string) string {
	r := strings.NewReplacer(
		"&", "&amp;",
		"<", "&lt;",
		">", "&gt;",
		`"`, "&quot;",
		"'", "&apos;",
	)
	return r.Replace(s)
}

func escapeMarkdownAlt(s string) string {
	r := strings.NewReplacer("[", "(", "]", ")", "\n", " ")
	return r.Replace(s)
}
