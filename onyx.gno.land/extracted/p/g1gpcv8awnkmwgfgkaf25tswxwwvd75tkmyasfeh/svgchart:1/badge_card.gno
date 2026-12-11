package svgchart

import "strings"

// ContributorBadge renders an on-chain civic-fintech badge SVG card.
func ContributorBadge(roundTitle, badgeTier, contribDisplay, addressShort string) string {
	rTitle := EscapeXML(truncateText(roundTitle, 40))
	tier := EscapeXML(truncateText(badgeTier, 28))
	contrib := EscapeXML(truncateText(contribDisplay, 24))
	addr := EscapeXML(truncateText(addressShort, 30))

	accent := "#27272A"
	bg := "#27272A"
	pillText := "#FAFAFA"
	if badgeTier == "Tavern Patron" || badgeTier == "Funded Builder" {
		accent = "#FFFFFF"
		bg = "#FFFFFF"
		pillText = "#09090B"
	}

	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="380" height="190" viewBox="0 0 380 190">`)
	b.WriteString(`<rect width="380" height="190" rx="14" fill="#09090B" stroke="#27272A" stroke-width="2"/>`)
	b.WriteString(`<g transform="translate(328, 20) scale(0.125)"><path fill="#FAFAFA" fill-rule="evenodd" d="M 60 16 H 196 A 44 44 0 0 1 240 60 V 196 A 44 44 0 0 1 196 240 H 60 A 44 44 0 0 1 16 196 V 60 A 44 44 0 0 1 60 16 Z M 48 208 A 160 160 0 0 1 208 48 A 160 160 0 0 1 48 208 Z M 109 109 H 147 V 147 H 109 Z"/></g>`)
	b.WriteString(`<rect x="20" y="20" width="144" height="26" rx="13" fill="` + bg + `" stroke="` + accent + `" stroke-width="1"/>`)
	b.WriteString(`<text x="34" y="37" font-family="ui-sans-serif, system-ui, sans-serif" font-size="11" font-weight="700" fill="` + pillText + `">` + tier + `</text>`)
	b.WriteString(`<text x="20" y="76" font-family="ui-sans-serif, system-ui, sans-serif" font-size="17" font-weight="700" fill="#FAFAFA">SeedSquare Proof</text>`)
	b.WriteString(`<text x="20" y="100" font-family="ui-sans-serif, system-ui, sans-serif" font-size="12" fill="#A1A1AA">` + rTitle + `</text>`)
	b.WriteString(`<line x1="20" y1="120" x2="360" y2="120" stroke="#27272A" stroke-width="1"/>`)
	b.WriteString(`<text x="20" y="145" font-family="ui-monospace, monospace" font-size="15" font-weight="700" fill="#FFFFFF">` + contrib + `</text>`)
	b.WriteString(`<text x="20" y="168" font-family="ui-monospace, monospace" font-size="11" fill="#A1A1AA">Holder: ` + addr + `</text>`)
	b.WriteString(`</svg>`)
	return b.String()
}
