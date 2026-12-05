// Package svgcard provides pure-Gno deterministic SVG generators for
// on-chain collectible edition cards and creator passport badges.
// Any Gno realm can import this package to render crisp, XSS-safe SVG art.
package svgcard

import (
	"strconv"
	"strings"
)

// EditionCardOptions configures an on-chain collectible edition card SVG.
type EditionCardOptions struct {
	TokenID       uint64
	Title         string
	AuthorHandle  string
	Slug          string
	Serial        int64
	MaxSupply     int64 // 0 means Open Edition
	PriceUgnot    int64
	CollectorAddr string
	BlockHeight   int64
}

// EscapeXML escapes special characters so user strings are safe inside SVG/XML.
func EscapeXML(s string) string {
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

// FormatGNOT formats micro-GNOT (ugnot, 1 GNOT = 1,000,000 ugnot) using exact integer math.
func FormatGNOT(ugnot int64) string {
	if ugnot <= 0 {
		return "0 GNOT"
	}
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	fracStr := strconv.FormatInt(frac, 10)
	for len(fracStr) < 6 {
		fracStr = "0" + fracStr
	}
	fracStr = strings.TrimRight(fracStr, "0")
	return strconv.FormatInt(whole, 10) + "." + fracStr + " GNOT"
}

// Truncate clips text to maxChars with an ASCII ellipsis if needed.
func Truncate(s string, maxChars int) string {
	if maxChars <= 3 || len(s) <= maxChars {
		return s
	}
	return s[:maxChars-3] + "..."
}

// ShortAddr shortens a Gno bech32 address for compact display.
func ShortAddr(addr string) string {
	if len(addr) <= 16 {
		return addr
	}
	return addr[:10] + "..." + addr[len(addr)-6:]
}

// hashString computes a deterministic FNV-1a 32-bit hash for visual motif seeding.
func hashString(s string) uint32 {
	var h uint32 = 2166136261
	for i := 0; i < len(s); i++ {
		h ^= uint32(s[i])
		h *= 16777619
	}
	return h
}

// RenderEditionCard generates a 640x400 Warm Newsprint & Vermilion archival SVG card
// with the Byline Folio Nib emblem and a deterministic 4x4 geometric stamp.
func RenderEditionCard(opts EditionCardOptions) string {
	seed := hashString(opts.AuthorHandle + "/" + opts.Slug + "#" + strconv.FormatInt(opts.Serial, 10))

	editionLabel := "EDITION #" + strconv.FormatInt(opts.Serial, 10)
	if opts.MaxSupply > 0 {
		editionLabel += " / " + strconv.FormatInt(opts.MaxSupply, 10)
	} else {
		editionLabel += " / OPEN"
	}

	priceLabel := "FREE COLLECT"
	if opts.PriceUgnot > 0 {
		priceLabel = FormatGNOT(opts.PriceUgnot)
	}

	line1, line2 := splitTitle(opts.Title, 28)

	// Deterministic 4x4 press stamp in Vermilion (#C84B31) on Warm Paper (#F6F4EE)
	var motif strings.Builder
	baseX := 512
	baseY := 40
	cell := 22
	for row := 0; row < 4; row++ {
		for col := 0; col < 4; col++ {
			bit := uint(row*4 + col)
			on := ((seed >> bit) & 1) == 1
			x := baseX + col*cell
			y := baseY + row*cell
			if on {
				motif.WriteString(`<rect x="`)
				motif.WriteString(strconv.Itoa(x))
				motif.WriteString(`" y="`)
				motif.WriteString(strconv.Itoa(y))
				motif.WriteString(`" width="16" height="16" fill="#C84B31"/>`)
			} else {
				motif.WriteString(`<rect x="`)
				motif.WriteString(strconv.Itoa(x))
				motif.WriteString(`" y="`)
				motif.WriteString(strconv.Itoa(y))
				motif.WriteString(`" width="16" height="16" fill="#E6E1D3"/>`)
			}
		}
	}

	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 640 400" width="640" height="400">`)
	b.WriteString(`<rect width="640" height="400" fill="#ECE8DD"/>`)
	b.WriteString(`<rect x="16" y="16" width="608" height="368" fill="#F6F4EE" stroke="#D5CFC0" stroke-width="1"/>`)
	// Folio Nib B-mark scaled cleanly at top-left (34, 34)
	b.WriteString(`<g transform="translate(34,34) scale(0.125)">`)
	b.WriteString(`<path fill-rule="evenodd" fill="#161614" d="M 60 32 L 104 54 L 104 92.4 A 68 68 0 1 1 60 156 Z M 128 128 A 28 28 0 1 0 128 184 A 28 28 0 1 0 128 128 Z"/>`)
	b.WriteString(`</g>`)
	b.WriteString(`<text x="72" y="56" fill="#161614" font-family="sans-serif" font-size="18" font-weight="700">Byline</text>`)
	b.WriteString(`<text x="40" y="94" fill="#C84B31" font-family="monospace" font-size="12" font-weight="700">`)
	b.WriteString(EscapeXML(editionLabel))
	b.WriteString(`</text>`)
	// Deterministic stamp
	b.WriteString(motif.String())
	// Hairline divider
	b.WriteString(`<line x1="40" y1="148" x2="600" y2="148" stroke="#D5CFC0" stroke-width="1"/>`)
	// Title lines
	b.WriteString(`<text x="40" y="198" fill="#161614" font-family="sans-serif" font-size="28" font-weight="700">`)
	b.WriteString(EscapeXML(line1))
	b.WriteString(`</text>`)
	if line2 != "" {
		b.WriteString(`<text x="40" y="234" fill="#161614" font-family="sans-serif" font-size="28" font-weight="700">`)
		b.WriteString(EscapeXML(line2))
		b.WriteString(`</text>`)
	}
	// Author & slug
	b.WriteString(`<text x="40" y="274" fill="#636058" font-family="monospace" font-size="14">by @`)
	b.WriteString(EscapeXML(Truncate(opts.AuthorHandle, 24)))
	b.WriteString(` / `)
	b.WriteString(EscapeXML(Truncate(opts.Slug, 28)))
	b.WriteString(`</text>`)
	// Footer divider
	b.WriteString(`<line x1="40" y1="306" x2="600" y2="306" stroke="#D5CFC0" stroke-width="1"/>`)
	// Collector, Price, Block
	b.WriteString(`<text x="40" y="334" fill="#636058" font-family="monospace" font-size="11">COLLECTOR</text>`)
	b.WriteString(`<text x="40" y="356" fill="#161614" font-family="monospace" font-size="13">`)
	b.WriteString(EscapeXML(ShortAddr(opts.CollectorAddr)))
	b.WriteString(`</text>`)

	b.WriteString(`<text x="270" y="334" fill="#636058" font-family="monospace" font-size="11">PRICE</text>`)
	b.WriteString(`<text x="270" y="356" fill="#C84B31" font-family="monospace" font-size="13" font-weight="700">`)
	b.WriteString(EscapeXML(priceLabel))
	b.WriteString(`</text>`)

	b.WriteString(`<text x="450" y="334" fill="#636058" font-family="monospace" font-size="11">TOKEN / BLOCK</text>`)
	b.WriteString(`<text x="450" y="356" fill="#161614" font-family="monospace" font-size="13">#`)
	b.WriteString(strconv.FormatUint(opts.TokenID, 10))
	b.WriteString(` / `)
	b.WriteString(strconv.FormatInt(opts.BlockHeight, 10))
	b.WriteString(`</text>`)

	b.WriteString(`</svg>`)
	return b.String()
}

// RenderProfileBadge generates a 560x160 on-chain creator passport SVG badge.
func RenderProfileBadge(handle, displayName string, posts, editions, tips int, totalUgnot int64) string {
	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 560 160" width="560" height="160">`)
	b.WriteString(`<rect width="560" height="160" fill="#ECE8DD"/>`)
	b.WriteString(`<rect x="10" y="10" width="540" height="140" fill="#F6F4EE" stroke="#D5CFC0" stroke-width="1"/>`)
	b.WriteString(`<text x="30" y="48" fill="#161614" font-family="sans-serif" font-size="22" font-weight="700">`)
	b.WriteString(EscapeXML(Truncate(displayName, 28)))
	b.WriteString(`</text>`)
	b.WriteString(`<text x="30" y="72" fill="#C84B31" font-family="monospace" font-size="13">@`)
	b.WriteString(EscapeXML(Truncate(handle, 24)))
	b.WriteString(`</text>`)
	b.WriteString(`<line x1="30" y1="92" x2="530" y2="92" stroke="#D5CFC0" stroke-width="1"/>`)

	b.WriteString(`<text x="30" y="114" fill="#636058" font-family="monospace" font-size="10">POSTS</text>`)
	b.WriteString(`<text x="30" y="134" fill="#161614" font-family="monospace" font-size="14" font-weight="700">`)
	b.WriteString(strconv.Itoa(posts))
	b.WriteString(`</text>`)

	b.WriteString(`<text x="140" y="114" fill="#636058" font-family="monospace" font-size="10">EDITIONS</text>`)
	b.WriteString(`<text x="140" y="134" fill="#161614" font-family="monospace" font-size="14" font-weight="700">`)
	b.WriteString(strconv.Itoa(editions))
	b.WriteString(`</text>`)

	b.WriteString(`<text x="260" y="114" fill="#636058" font-family="monospace" font-size="10">TIPS</text>`)
	b.WriteString(`<text x="260" y="134" fill="#161614" font-family="monospace" font-size="14" font-weight="700">`)
	b.WriteString(strconv.Itoa(tips))
	b.WriteString(`</text>`)

	b.WriteString(`<text x="360" y="114" fill="#636058" font-family="monospace" font-size="10">EARNED</text>`)
	b.WriteString(`<text x="360" y="134" fill="#C84B31" font-family="monospace" font-size="14" font-weight="700">`)
	b.WriteString(EscapeXML(FormatGNOT(totalUgnot)))
	b.WriteString(`</text>`)

	b.WriteString(`</svg>`)
	return b.String()
}

func splitTitle(title string, maxPerLine int) (string, string) {
	title = strings.TrimSpace(title)
	if len(title) <= maxPerLine {
		return title, ""
	}
	cut := maxPerLine
	for i := maxPerLine; i > 0; i-- {
		if title[i] == ' ' {
			cut = i
			break
		}
	}
	line1 := strings.TrimSpace(title[:cut])
	rest := strings.TrimSpace(title[cut:])
	return line1, Truncate(rest, maxPerLine)
}
