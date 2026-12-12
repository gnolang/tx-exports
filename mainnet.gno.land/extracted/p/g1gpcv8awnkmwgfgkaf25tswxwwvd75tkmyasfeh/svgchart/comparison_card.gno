package svgchart

import "strings"

// ComparisonCard renders a two-column contrast card (e.g. Whale vs. Community Crowd).
func ComparisonCard(leftLabel, leftVal, rightLabel, rightVal, subtitle string) string {
	lLabel := EscapeXML(truncateText(leftLabel, 34))
	lVal := EscapeXML(truncateText(leftVal, 30))
	rLabel := EscapeXML(truncateText(rightLabel, 34))
	rVal := EscapeXML(truncateText(rightVal, 30))
	sub := EscapeXML(truncateText(subtitle, 72))

	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="680" height="148" viewBox="0 0 680 148">`)
	b.WriteString(`<rect width="680" height="148" rx="12" fill="#FFFFFF" stroke="#E4E4E7"/>`)
	b.WriteString(`<text x="24" y="28" font-family="ui-sans-serif, system-ui, sans-serif" font-size="13" font-weight="700" fill="#52525B">` + sub + `</text>`)

	// Left comparison box (muted monochrome for whale/collusion baseline)
	b.WriteString(`<rect x="24" y="42" width="306" height="84" rx="8" fill="#F4F4F5" stroke="#D4D4D8"/>`)
	b.WriteString(`<text x="40" y="70" font-family="ui-sans-serif, system-ui, sans-serif" font-size="12" font-weight="600" fill="#71717A">` + lLabel + `</text>`)
	b.WriteString(`<text x="40" y="102" font-family="ui-monospace, monospace" font-size="18" font-weight="700" fill="#52525B">` + lVal + `</text>`)

	// Right comparison box (high-contrast monochrome for community match)
	b.WriteString(`<rect x="350" y="42" width="306" height="84" rx="8" fill="#09090B" stroke="#09090B"/>`)
	b.WriteString(`<text x="366" y="70" font-family="ui-sans-serif, system-ui, sans-serif" font-size="12" font-weight="600" fill="#A1A1AA">` + rLabel + `</text>`)
	b.WriteString(`<text x="366" y="102" font-family="ui-monospace, monospace" font-size="18" font-weight="700" fill="#FFFFFF">` + rVal + `</text>`)

	b.WriteString(`</svg>`)
	return b.String()
}
