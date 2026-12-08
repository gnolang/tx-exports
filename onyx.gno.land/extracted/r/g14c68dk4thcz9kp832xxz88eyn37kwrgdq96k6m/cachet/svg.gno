package cachet

import (
	"encoding/base64"
	"strconv"
	"strings"
)

// Wax-seal and envelope art, rendered as data-URI images for gnoweb.

const sealEdge = "M182.0 100.0Q196.8 115.3 178.0 125.3Q187.3 144.5 166.3 148.2Q169.3 169.3 148.2 166.3Q144.5 187.3 125.3 178.0Q115.3 196.8 100.0 182.0Q84.7 196.8 74.7 178.0Q55.5 187.3 51.8 166.3Q30.7 169.3 33.7 148.2Q12.7 144.5 22.0 125.3Q3.2 115.3 18.0 100.0Q3.2 84.7 22.0 74.7Q12.7 55.5 33.7 51.8Q30.7 30.7 51.8 33.7Q55.5 12.7 74.7 22.0Q84.7 3.2 100.0 18.0Q115.3 3.2 125.3 22.0Q144.5 12.7 148.2 33.7Q169.3 30.7 166.3 51.8Q187.3 55.5 178.0 74.7Q196.8 84.7 182.0 100.0Z"

// tierColors: wax, shade, highlight.
func tierColors(tier string) (string, string, string) {
	switch tier {
	case TierDNSSEC:
		return "#C9A227", "#8A6D12", "#F3DD8A" // gold
	case TierWitnessed:
		return "#9AA3AD", "#5F6870", "#DDE3E8" // silver
	case TierSeeded:
		return "#B0652A", "#6E3A14", "#E3A06A" // bronze
	}
	return "#9B1C1C", "#5E0E0E", "#D9534F" // sealing-wax red
}

func svgEscape(s string) string {
	r := strings.NewReplacer("&", "&amp;", "<", "&lt;", ">", "&gt;", `"`, "&quot;", "'", "&#39;")
	return r.Replace(s)
}

// sealSVG draws a wax seal with a label in the middle and a caption below.
func sealSVG(label, caption, tier string) string {
	wax, shade, hi := tierColors(tier)
	// Fit the label inside the inner ring (about 104px wide).
	n := len(label)
	if n == 0 {
		n = 1
	}
	px := 170 / n
	if px > 24 {
		px = 24
	}
	if px < 9 {
		px = 9
	}
	size := strconv.Itoa(px)
	fit := ""
	if px*n*6/10 > 104 {
		fit = ` textLength="104" lengthAdjust="spacingAndGlyphs"`
	}
	return `<svg xmlns="http://www.w3.org/2000/svg" width="220" height="240" viewBox="0 0 200 218">` +
		`<defs><radialGradient id="w" cx="38%" cy="32%" r="75%"><stop offset="0" stop-color="` + hi + `"/>` +
		`<stop offset=".45" stop-color="` + wax + `"/><stop offset="1" stop-color="` + shade + `"/></radialGradient></defs>` +
		`<path d="` + sealEdge + `" fill="url(#w)" stroke="` + shade + `" stroke-width="1.5"/>` +
		`<circle cx="100" cy="100" r="62" fill="none" stroke="` + shade + `" stroke-width="3" opacity=".55"/>` +
		`<circle cx="100" cy="100" r="56" fill="none" stroke="` + hi + `" stroke-width="1" opacity=".6"/>` +
		`<text x="100" y="78" text-anchor="middle" font-family="Georgia,serif" font-size="11" letter-spacing="3" fill="` + shade + `">CACHET</text>` +
		`<text x="100" y="109" text-anchor="middle" font-family="Georgia,serif" font-weight="bold" font-size="` + size + `"` + fit + ` fill="#FFF8EE">` + svgEscape(label) + `</text>` +
		`<text x="100" y="134" text-anchor="middle" font-family="Georgia,serif" font-size="10" letter-spacing="2" fill="` + shade + `">` + svgEscape(strings.ToUpper(tier)) + `</text>` +
		`<text x="100" y="212" text-anchor="middle" font-family="Helvetica,Arial,sans-serif" font-size="11" fill="#555">` + svgEscape(caption) + `</text>` +
		`</svg>`
}

// envelopeSVG draws a sealed (or opened) envelope for a drop.
func envelopeSVG(amount, status string) string {
	wax, shade, hi := tierColors("")
	flap := `<path d="M20 40 L160 125 L300 40" fill="#F4E9D8" stroke="#C8B79E" stroke-width="2"/>`
	seal := `<circle cx="160" cy="122" r="24" fill="` + wax + `" stroke="` + shade + `" stroke-width="2"/>` +
		`<circle cx="160" cy="122" r="16" fill="none" stroke="` + hi + `" stroke-width="1.5"/>` +
		`<text x="160" y="128" text-anchor="middle" font-family="Georgia,serif" font-weight="bold" font-size="16" fill="#FFF8EE">C</text>`
	if status == DropClaimed {
		flap = `<path d="M20 40 L160 -20 L300 40" fill="#EFE2CC" stroke="#C8B79E" stroke-width="2"/>`
		seal = `<text x="160" y="125" text-anchor="middle" font-family="Georgia,serif" font-size="14" fill="#2E7D32">✓ claimed</text>`
	}
	return `<svg xmlns="http://www.w3.org/2000/svg" width="320" height="230" viewBox="0 -24 320 254">` +
		`<rect x="20" y="40" width="280" height="170" rx="6" fill="#FBF4E8" stroke="#C8B79E" stroke-width="2"/>` +
		`<path d="M20 210 L130 120 M300 210 L190 120" stroke="#DCCBB0" stroke-width="2"/>` +
		flap + seal +
		`<text x="160" y="190" text-anchor="middle" font-family="Georgia,serif" font-size="20" fill="#5B4636">` + svgEscape(amount) + `</text>` +
		`</svg>`
}

func svgImage(alt, svg string) string {
	return "![" + alt + "](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg)) + ")"
}
