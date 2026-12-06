// Package svgcard provides pure-Gno deterministic SVG generators for
// on-chain Swiss editorial collectible edition cards, GRC721 data URIs,
// citation royalty DAG diagrams, and creator passport badges.
package svgcard

import (
	"encoding/base64"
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
	ContentHash   string // Optional SHA-256 prefix for provenance stamp
}

// CitationNode represents an upstream cited article in a citation royalty graph.
type CitationNode struct {
	PostID       uint64
	Title        string
	AuthorHandle string
	ShareBps     int64
}

type artPalette struct {
	band      string
	secondary string
	soft      string
	highlight string
}

var artPalettes = []artPalette{
	{band: "#C84B31", secondary: "#171614", soft: "#E7DFD0", highlight: "#F6F4EE"},
	{band: "#1E3A2F", secondary: "#C84B31", soft: "#DDE5DF", highlight: "#F6F4EE"},
	{band: "#231F1C", secondary: "#D97757", soft: "#E6DFD3", highlight: "#E6B86A"},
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

// FormatBpsPercent formats basis points (e.g. 500 -> "5%", 334 -> "3.34%").
func FormatBpsPercent(bps int64) string {
	if bps <= 0 {
		return "0%"
	}
	whole := bps / 100
	rem := bps % 100
	if rem == 0 {
		return strconv.FormatInt(whole, 10) + "%"
	}
	remStr := strconv.FormatInt(rem, 10)
	if len(remStr) < 2 {
		remStr = "0" + remStr
	}
	remStr = strings.TrimRight(remStr, "0")
	return strconv.FormatInt(whole, 10) + "." + remStr + "%"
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

func pad3(n int64) string {
	s := strconv.FormatInt(n, 10)
	for len(s) < 3 {
		s = "0" + s
	}
	return s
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

func wrapTitle(title string, maxPerLine, maxLines int) []string {
	title = strings.TrimSpace(title)
	if title == "" {
		return []string{"Untitled Edition"}
	}
	words := strings.Fields(title)
	var lines []string
	cur := ""
	for _, w := range words {
		cand := w
		if cur != "" {
			cand = cur + " " + w
		}
		if len(cand) <= maxPerLine {
			cur = cand
		} else {
			if cur != "" {
				lines = append(lines, cur)
			}
			cur = w
			if len(lines) == maxLines-1 {
				break
			}
		}
	}
	if cur != "" && len(lines) < maxLines {
		lines = append(lines, Truncate(cur, maxPerLine))
	}
	return lines
}

// RenderEditionCard generates a 640x400 Swiss editorial collectible print SVG.
func RenderEditionCard(opts EditionCardOptions) string {
	seed := hashString(opts.AuthorHandle + "/" + opts.Slug + "#" + strconv.FormatInt(opts.Serial, 10))
	art := artPalettes[int(seed)%len(artPalettes)]
	variant := (seed >> 3) % 3
	seedStr := strconv.FormatUint(uint64(seed), 10)

	editionLabel := "NO. " + pad3(opts.Serial) + " / OPEN"
	if opts.MaxSupply > 0 {
		editionLabel = "NO. " + pad3(opts.Serial) + " / " + pad3(opts.MaxSupply)
	}

	priceLabel := "FREE"
	if opts.PriceUgnot > 0 {
		priceLabel = FormatGNOT(opts.PriceUgnot)
	}

	lines := wrapTitle(opts.Title, 21, 3)

	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 640 400" width="640" height="400">`)
	b.WriteString(`<defs><clipPath id="ac`)
	b.WriteString(seedStr)
	b.WriteString(`"><rect x="412" y="20" width="208" height="296" rx="10"/></clipPath></defs>`)

	b.WriteString(`<rect width="640" height="400" fill="#F8F6F1"/>`)
	b.WriteString(`<rect x="12" y="12" width="616" height="376" rx="12" fill="none" stroke="#DAD5C8" stroke-width="1"/>`)

	b.WriteString(`<g stroke="#171614" stroke-width="1" opacity="0.28" fill="none">`)
	b.WriteString(`<path d="M 22 28 V 22 H 28"/><path d="M 612 22 H 618 V 28"/>`)
	b.WriteString(`<path d="M 22 372 V 378 H 28"/><path d="M 612 378 H 618 V 372"/></g>`)

	b.WriteString(`<g transform="translate(32,30) scale(0.115)">`)
	b.WriteString(`<path fill-rule="evenodd" fill="#171614" d="M 60 32 L 104 54 L 104 92.4 A 68 68 0 1 1 60 156 Z M 128 128 A 28 28 0 1 0 128 184 A 28 28 0 1 0 128 128 Z"/></g>`)
	b.WriteString(`<text x="66" y="50" fill="#171614" font-family="sans-serif" font-size="16" font-weight="700">Byline</text>`)

	b.WriteString(`<rect x="250" y="31" width="142" height="26" rx="6" fill="#171614"/>`)
	b.WriteString(`<text x="321" y="48" text-anchor="middle" fill="#F8F6F1" font-family="monospace" font-size="11" font-weight="600">`)
	b.WriteString(EscapeXML(editionLabel))
	b.WriteString(`</text>`)

	b.WriteString(`<line x1="34" y1="76" x2="392" y2="76" stroke="#DAD5C8" stroke-width="1"/>`)

	for i, line := range lines {
		y := 128 + i*38
		b.WriteString(`<text x="34" y="`)
		b.WriteString(strconv.Itoa(y))
		b.WriteString(`" fill="#171614" font-family="sans-serif" font-size="30" font-weight="700">`)
		b.WriteString(EscapeXML(line))
		b.WriteString(`</text>`)
	}

	b.WriteString(`<text x="34" y="258" fill="#C84B31" font-family="monospace" font-size="13" font-weight="600">@`)
	b.WriteString(EscapeXML(Truncate(opts.AuthorHandle, 24)))
	b.WriteString(`</text>`)
	b.WriteString(`<text x="34" y="280" fill="#6B675E" font-family="monospace" font-size="11">/`)
	b.WriteString(EscapeXML(Truncate(opts.Slug, 32)))
	b.WriteString(`</text>`)
	if opts.ContentHash != "" {
		b.WriteString(`<text x="34" y="302" fill="#6B675E" font-family="monospace" font-size="10">SHA256: `)
		b.WriteString(EscapeXML(Truncate(opts.ContentHash, 18)))
		b.WriteString(`</text>`)
	}

	b.WriteString(`<g clip-path="url(#ac`)
	b.WriteString(seedStr)
	b.WriteString(`)">`)
	b.WriteString(`<rect x="412" y="20" width="208" height="296" fill="`)
	b.WriteString(art.secondary)
	b.WriteString(`"/>`)

	switch variant {
	case 0:
		b.WriteString(`<circle cx="516" cy="128" r="92" fill="` + art.band + `"/>`)
		b.WriteString(`<circle cx="516" cy="128" r="42" fill="` + art.secondary + `"/>`)
		b.WriteString(`<rect x="412" y="218" width="208" height="98" fill="` + art.soft + `"/>`)
		b.WriteString(`<circle cx="566" cy="264" r="28" fill="` + art.band + `"/>`)
		b.WriteString(`<line x1="436" y1="246" x2="520" y2="246" stroke="` + art.secondary + `" stroke-width="6"/>`)
		b.WriteString(`<line x1="436" y1="264" x2="492" y2="264" stroke="` + art.secondary + `" stroke-width="6"/>`)
	case 1:
		b.WriteString(`<rect x="412" y="20" width="104" height="296" fill="` + art.band + `"/>`)
		b.WriteString(`<circle cx="516" cy="168" r="78" fill="` + art.soft + `"/>`)
		b.WriteString(`<circle cx="516" cy="168" r="32" fill="` + art.secondary + `"/>`)
		b.WriteString(`<rect x="440" y="44" width="152" height="14" fill="` + art.highlight + `" opacity="0.85"/>`)
		b.WriteString(`<rect x="440" y="276" width="90" height="10" fill="` + art.highlight + `" opacity="0.65"/>`)
	default:
		b.WriteString(`<path d="M 412 180 Q 516 70 620 180 L 620 316 L 412 316 Z" fill="` + art.band + `"/>`)
		b.WriteString(`<circle cx="516" cy="108" r="46" fill="` + art.highlight + `"/>`)
		b.WriteString(`<circle cx="516" cy="242" r="54" fill="` + art.secondary + `"/>`)
		b.WriteString(`<circle cx="516" cy="242" r="20" fill="` + art.highlight + `"/>`)
	}

	b.WriteString(`<text x="604" y="302" text-anchor="end" fill="` + art.highlight + `" opacity="0.6" font-family="monospace" font-size="10">#`)
	b.WriteString(strconv.FormatUint(opts.TokenID, 10))
	b.WriteString(`</text></g>`)

	b.WriteString(`<line x1="34" y1="330" x2="606" y2="330" stroke="#DAD5C8" stroke-width="1"/>`)
	b.WriteString(`<text x="34" y="352" fill="#6B675E" font-family="monospace" font-size="10">COLLECTOR</text>`)
	b.WriteString(`<text x="34" y="370" fill="#171614" font-family="monospace" font-size="12">`)
	b.WriteString(EscapeXML(ShortAddr(opts.CollectorAddr)))
	b.WriteString(`</text>`)

	b.WriteString(`<line x1="218" y1="342" x2="218" y2="374" stroke="#DAD5C8" stroke-width="1"/>`)
	b.WriteString(`<text x="236" y="352" fill="#6B675E" font-family="monospace" font-size="10">PRICE</text>`)
	b.WriteString(`<text x="236" y="370" fill="#C84B31" font-family="monospace" font-size="12" font-weight="700">`)
	b.WriteString(EscapeXML(priceLabel))
	b.WriteString(`</text>`)

	b.WriteString(`<line x1="392" y1="342" x2="392" y2="374" stroke="#DAD5C8" stroke-width="1"/>`)

	b.WriteString(`<g fill="#171614" opacity="0.68">`)
	bx := 434
	for i := 0; i < 20; i++ {
		w := 2
		if ((seed >> uint(i%24)) & 1) == 1 {
			w = 4
		}
		b.WriteString(`<rect x="`)
		b.WriteString(strconv.Itoa(bx))
		b.WriteString(`" y="346" width="`)
		b.WriteString(strconv.Itoa(w))
		b.WriteString(`" height="24"/>`)
		bx += w + 3
	}
	b.WriteString(`</g></svg>`)
	return b.String()
}

// RenderEditionDataURI returns a GRC721-compatible on-chain base64 SVG data URI.
func RenderEditionDataURI(opts EditionCardOptions) string {
	svg := RenderEditionCard(opts)
	return "data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg))
}

// RenderCitationGraphSVG renders a pure-integer SVG diagram showing an article's
// upstream citation royalty DAG for native gnoweb Markdown rendering.
func RenderCitationGraphSVG(postID uint64, title, authorHandle string, citations []CitationNode) string {
	h := 120 + len(citations)*68
	if h < 180 {
		h = 180
	}
	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 640 `)
	b.WriteString(strconv.Itoa(h))
	b.WriteString(`" width="640" height="`)
	b.WriteString(strconv.Itoa(h))
	b.WriteString(`">`)
	b.WriteString(`<rect width="640" height="` + strconv.Itoa(h) + `" fill="#F8F6F1" rx="10"/>`)
	b.WriteString(`<rect x="8" y="8" width="624" height="` + strconv.Itoa(h-16) + `" fill="none" stroke="#DAD5C8" stroke-width="1" rx="8"/>`)

	// Source article node on the left
	midY := h / 2
	b.WriteString(`<rect x="24" y="` + strconv.Itoa(midY-34) + `" width="210" height="68" rx="8" fill="#171614"/>`)
	b.WriteString(`<text x="38" y="` + strconv.Itoa(midY-10) + `" fill="#C84B31" font-family="monospace" font-size="10">POST #` + strconv.FormatUint(postID, 10) + `</text>`)
	b.WriteString(`<text x="38" y="` + strconv.Itoa(midY+8) + `" fill="#F8F6F1" font-family="sans-serif" font-size="12" font-weight="700">` + EscapeXML(Truncate(title, 24)) + `</text>`)
	b.WriteString(`<text x="38" y="` + strconv.Itoa(midY+24) + `" fill="#B5B0A6" font-family="monospace" font-size="10">@` + EscapeXML(Truncate(authorHandle, 20)) + `</text>`)

	if len(citations) == 0 {
		b.WriteString(`<text x="270" y="` + strconv.Itoa(midY+4) + `" fill="#6B675E" font-family="monospace" font-size="12">Original work (no upstream citations)</text>`)
		b.WriteString(`</svg>`)
		return b.String()
	}

	startY := 28
	for i, c := range citations {
		cy := startY + i*68 + 26
		// Orthogonal connector line
		b.WriteString(`<path d="M 234 ` + strconv.Itoa(midY) + ` H 290 V ` + strconv.Itoa(cy) + ` H 356" fill="none" stroke="#C84B31" stroke-width="2"/>`)
		b.WriteString(`<rect x="294" y="` + strconv.Itoa(cy-10) + `" width="56" height="20" rx="4" fill="#C84B31"/>`)
		b.WriteString(`<text x="322" y="` + strconv.Itoa(cy+4) + `" text-anchor="middle" fill="#F8F6F1" font-family="monospace" font-size="10" font-weight="700">` + EscapeXML(FormatBpsPercent(c.ShareBps)) + `</text>`)

		// Cited node on right
		b.WriteString(`<rect x="356" y="` + strconv.Itoa(cy-26) + `" width="256" height="52" rx="8" fill="#FFFFFF" stroke="#DAD5C8" stroke-width="1"/>`)
		b.WriteString(`<text x="370" y="` + strconv.Itoa(cy-6) + `" fill="#171614" font-family="sans-serif" font-size="12" font-weight="700">#` + strconv.FormatUint(c.PostID, 10) + ` ` + EscapeXML(Truncate(c.Title, 26)) + `</text>`)
		b.WriteString(`<text x="370" y="` + strconv.Itoa(cy+14) + `" fill="#6B675E" font-family="monospace" font-size="10">@` + EscapeXML(Truncate(c.AuthorHandle, 22)) + ` receives royalty</text>`)
	}

	b.WriteString(`</svg>`)
	return b.String()
}

// RenderProfileBadge generates a 560x160 on-chain creator passport SVG badge.
func RenderProfileBadge(handle, displayName string, posts, editions, tips int, totalUgnot int64) string {
	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 560 160" width="560" height="160">`)
	b.WriteString(`<rect width="560" height="160" fill="#ECE8DD"/>`)
	b.WriteString(`<rect x="10" y="10" width="540" height="140" rx="10" fill="#F8F6F1" stroke="#DAD5C8" stroke-width="1"/>`)
	b.WriteString(`<text x="30" y="48" fill="#171614" font-family="sans-serif" font-size="22" font-weight="700">`)
	b.WriteString(EscapeXML(Truncate(displayName, 28)))
	b.WriteString(`</text>`)
	b.WriteString(`<text x="30" y="72" fill="#C84B31" font-family="monospace" font-size="13">@`)
	b.WriteString(EscapeXML(Truncate(handle, 24)))
	b.WriteString(`</text>`)
	b.WriteString(`<line x1="30" y1="92" x2="530" y2="92" stroke="#DAD5C8" stroke-width="1"/>`)

	b.WriteString(`<text x="30" y="114" fill="#6B675E" font-family="monospace" font-size="10">POSTS</text>`)
	b.WriteString(`<text x="30" y="134" fill="#171614" font-family="monospace" font-size="14" font-weight="700">`)
	b.WriteString(strconv.Itoa(posts))
	b.WriteString(`</text>`)

	b.WriteString(`<text x="140" y="114" fill="#6B675E" font-family="monospace" font-size="10">EDITIONS</text>`)
	b.WriteString(`<text x="140" y="134" fill="#171614" font-family="monospace" font-size="14" font-weight="700">`)
	b.WriteString(strconv.Itoa(editions))
	b.WriteString(`</text>`)

	b.WriteString(`<text x="260" y="114" fill="#6B675E" font-family="monospace" font-size="10">TIPS</text>`)
	b.WriteString(`<text x="260" y="134" fill="#171614" font-family="monospace" font-size="14" font-weight="700">`)
	b.WriteString(strconv.Itoa(tips))
	b.WriteString(`</text>`)

	b.WriteString(`<text x="360" y="114" fill="#6B675E" font-family="monospace" font-size="10">EARNED</text>`)
	b.WriteString(`<text x="360" y="134" fill="#C84B31" font-family="monospace" font-size="14" font-weight="700">`)
	b.WriteString(EscapeXML(FormatGNOT(totalUgnot)))
	b.WriteString(`</text>`)

	b.WriteString(`</svg>`)
	return b.String()
}
