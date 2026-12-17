// Package linkcard draws link-in-bio pages for gnoweb: themed profile
// cards, link buttons and a unique gnome avatar for any seed, all as
// inline SVG images, plus the escaping and link checks a realm needs
// before it puts user text into markdown.
//
// It holds no state, so any realm can import it:
//
//	card := linkcard.Card(linkcard.Profile{
//		Name: "Ada", Handle: "ada", Bio: "Builder",
//		AvatarSeed: "ada", Theme: "midnight",
//	})
//	btn := linkcard.Button("My blog", "https://example.com", "midnight")
package linkcard

import (
	"encoding/base64"
	"strings"
)

const (
	CardWidth  = 640
	CardHeight = 268
	ArmWidth   = 640
	ArmHeight  = 64
)

// Profile is what a card shows.
type Profile struct {
	Name       string
	Handle     string
	Bio        string
	AvatarSeed string
	Theme      string
	Badge      string // short line under the bio, e.g. "12 cheers · 3 tips"
}

// Image wraps an SVG document as a markdown image gnoweb can display.
func Image(alt, svgDoc string) string {
	return "![" + EscapeMarkdown(alt) + "](data:image/svg+xml;base64," +
		base64.StdEncoding.EncodeToString([]byte(svgDoc)) + ")"
}

// CardSVG draws a profile as a hanging tavern sign: a wooden board on
// two chains, carved border, the gnome in a medallion and the name painted
// on. Wood grain is procedural, seeded by the handle, so no two signs share
// the same planks. It returns a standalone SVG document.
func CardSVG(p Profile) string {
	t := GetTheme(p.Theme)
	w, h := itoa(CardWidth), itoa(CardHeight)
	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="` + w + `" height="` + h +
		`" viewBox="0 0 ` + w + ` ` + h + `" font-family="` + t.Font + `">`)
	b.WriteString(`<defs><linearGradient id="bg" x1="0" y1="0" x2="1" y2="1">` +
		`<stop offset="0" stop-color="` + t.BgFrom + `"/><stop offset="1" stop-color="` + t.BgTo + `"/>` +
		`</linearGradient>` + grainFilter("gr", p.Handle, "0.006 0.16") +
		`<clipPath id="bd"><rect x="12" y="46" width="616" height="218" rx="20"/></clipPath></defs>`)

	// Iron rod and chains.
	b.WriteString(`<rect x="60" y="6" width="520" height="9" rx="4.5" fill="#2b2b30"/>` +
		`<rect x="60" y="7" width="520" height="2.5" rx="1.2" fill="#ffffff" fill-opacity="0.18"/>` +
		`<circle cx="60" cy="10.5" r="8" fill="#2b2b30"/><circle cx="580" cy="10.5" r="8" fill="#2b2b30"/>`)
	for _, x := range []int{130, 510} {
		b.WriteString(chain(x, 14, 4))
	}

	// The board: paint, grain, carved bevel, nails.
	b.WriteString(`<rect x="12" y="46" width="616" height="218" rx="20" fill="url(#bg)"/>` +
		`<rect x="12" y="46" width="616" height="218" fill="#000" filter="url(#gr)" opacity="0.22" clip-path="url(#bd)"/>` +
		`<rect x="12.5" y="46.5" width="615" height="217" rx="19.5" fill="none" stroke="#000" stroke-opacity="0.45"/>` +
		`<rect x="28" y="62" width="584" height="186" rx="11" fill="none" stroke="#000" stroke-opacity="0.32" stroke-width="3"/>` +
		`<rect x="29.5" y="63.5" width="584" height="186" rx="11" fill="none" stroke="#fff" stroke-opacity="0.16" stroke-width="1.5"/>`)
	for _, c := range [][2]int{{130, 54}, {510, 54}, {40, 236}, {600, 236}} {
		b.WriteString(nail(c[0], c[1]))
	}

	// Gnome medallion.
	b.WriteString(`<circle cx="114" cy="156" r="70" fill="` + t.Accent + `" fill-opacity="0.16" stroke="` + t.Accent +
		`" stroke-width="4"/><circle cx="114" cy="156" r="62" fill="none" stroke="#000" stroke-opacity="0.25" stroke-width="1.5"/>` +
		`<g transform="translate(55 97) scale(0.98)">` + gnomeShapes(Traits(p.AvatarSeed)) + `</g>`)

	// Painted name, carved handle, bio.
	name := p.Name
	if name == "" {
		name = p.Handle
	}
	x := "214"
	nameEsc := EscapeXML(Truncate(name, 22))
	b.WriteString(`<g font-family="` + t.Display + `" font-size="36" font-weight="700">` +
		`<text x="216" y="122" fill="#000" fill-opacity="0.35">` + nameEsc + `</text>` +
		`<text x="` + x + `" y="120" fill="` + t.Text + `">` + nameEsc + `</text></g>`)
	b.WriteString(`<text x="` + x + `" y="148" font-size="14" letter-spacing="3" font-weight="700" fill="` + t.Accent + `">@` +
		EscapeXML(strings.ToUpper(Truncate(p.Handle, 26))) + `</text>`)
	b.WriteString(`<path d="M214 162 h78 M300 162 h78" stroke="` + t.Accent + `" stroke-opacity="0.55" stroke-width="1.5"/>` +
		`<path d="M296 157.5 l4.5 4.5 -4.5 4.5 -4.5 -4.5 z" fill="` + t.Accent + `"/>`)
	for i, line := range wrap(p.Bio, 44, 2) {
		b.WriteString(`<text x="` + x + `" y="` + itoa(int64(190+i*23)) + `" font-size="16" fill="` + t.Muted + `">` +
			EscapeXML(line) + `</text>`)
	}
	if p.Badge != "" {
		b.WriteString(`<text x="596" y="238" font-size="12.5" letter-spacing="1" text-anchor="end" fill="` + t.Accent + `">` +
			EscapeXML(Truncate(p.Badge, 60)) + `</text>`)
	}
	b.WriteString(`</svg>`)
	return b.String()
}

// grainFilter defines an SVG filter that paints wood grain: noise
// stretched along the board, seeded so each sign differs.
func grainFilter(id, seed, freq string) string {
	return `<filter id="` + id + `" x="0" y="0" width="100%" height="100%">` +
		`<feTurbulence type="fractalNoise" baseFrequency="` + freq + `" numOctaves="3" seed="` + itoa(int64(seedNum(seed))) + `"/>` +
		`<feColorMatrix values="0 0 0 0 0  0 0 0 0 0  0 0 0 0 0  0 0 0 -1.6 1.1"/></filter>`
}

// seedNum turns a string into a small stable number for noise seeds.
func seedNum(s string) int {
	n := 7
	for i := 0; i < len(s); i++ {
		n = (n*31 + int(s[i])) % 997
	}
	return n
}

// chain draws n links of iron chain hanging from (x, y).
func chain(x, y, n int) string {
	var b strings.Builder
	for i := 0; i < n; i++ {
		cy := y + 4 + i*8
		if i%2 == 0 {
			b.WriteString(`<ellipse cx="` + itoa(int64(x)) + `" cy="` + itoa(int64(cy)) + `" rx="3.5" ry="6" fill="none" stroke="#2b2b30" stroke-width="3"/>`)
		} else {
			b.WriteString(`<rect x="` + itoa(int64(x-1)) + `" y="` + itoa(int64(cy-6)) + `" width="2" height="12" rx="1" fill="#4a4a52"/>`)
		}
	}
	return b.String()
}

// nail draws a nail head at (x, y).
func nail(x, y int) string {
	xs, ys := itoa(int64(x)), itoa(int64(y))
	return `<circle cx="` + xs + `" cy="` + ys + `" r="4.5" fill="#1c1c20" fill-opacity="0.75"/>` +
		`<circle cx="` + itoa(int64(x-1)) + `" cy="` + itoa(int64(y-1)) + `" r="1.6" fill="#fff" fill-opacity="0.35"/>`
}

// Card returns the profile card as a markdown image.
func Card(p Profile) string {
	alt := p.Name
	if alt == "" {
		alt = p.Handle
	}
	return Image(alt+" on Signpost", CardSVG(p))
}

// ArmSVG draws a link as one arm of a wooden signpost: a painted board
// cut to a point, held by an iron bracket. Arms with consecutive n tilt a
// little differently, as hand-built signposts do. It returns a
// standalone SVG document.
func ArmSVG(label, theme string, n int) string {
	t := GetTheme(theme)
	w, h := itoa(ArmWidth), itoa(ArmHeight)
	tilt := []string{"-0.8", "0.6", "-0.4", "0.9"}[n%4]
	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="` + w + `" height="` + h +
		`" viewBox="0 0 ` + w + ` ` + h + `">`)
	b.WriteString(`<defs>` + grainFilter("ag", label+itoa(int64(n)), "0.008 0.3") +
		`<clipPath id="ac"><path d="` + armPath + `"/></clipPath></defs>`)
	b.WriteString(`<g transform="rotate(` + tilt + ` 300 32)">`)
	// Shadow, painted board, grain, carved edge, top highlight.
	b.WriteString(`<path d="` + armPath + `" transform="translate(2 3)" fill="#000" fill-opacity="0.3"/>` +
		`<path d="` + armPath + `" fill="` + t.ButtonBg + `"/>` +
		`<rect x="10" y="8" width="600" height="50" fill="#000" filter="url(#ag)" opacity="0.13" clip-path="url(#ac)"/>` +
		`<path d="` + armPath + `" fill="none" stroke="#000" stroke-opacity="0.4" stroke-width="1.5"/>` +
		`<path d="M22 13.5 h540" stroke="#fff" stroke-opacity="0.25" stroke-width="1.5"/>` +
		`<path d="M22 52.5 h540" stroke="#000" stroke-opacity="0.18" stroke-width="1.5"/>`)
	// Iron bracket strap with two nails.
	b.WriteString(`<rect x="30" y="9" width="16" height="46" rx="2" fill="#2b2b30"/>` +
		`<rect x="31" y="10" width="3" height="44" fill="#fff" fill-opacity="0.15"/>` +
		nail(38, 20) + nail(38, 44))
	b.WriteString(`<text x="66" y="40" font-family="` + t.Display + `" font-size="21" font-weight="700" letter-spacing="0.4" fill="` +
		t.ButtonFg + `">` + EscapeXML(Truncate(label, 40)) + `</text>`)
	b.WriteString(`<path d="M536 26 l8 6 -8 6" fill="none" stroke="` + t.ButtonFg + `" stroke-opacity="0.55" stroke-width="2.5" stroke-linecap="round"/>`)
	b.WriteString(`</g></svg>`)
	return b.String()
}

// armPath is the outline of a signpost arm: a board with a short point.
const armPath = "M16 9 h548 q4 0 7 3 l26 18 q3 2 0 4 l-26 18 q-3 3 -7 3 h-548 q-4 0 -4 -4 v-38 q0 -4 4 -4 z"

// ButtonSVG is ArmSVG for a single arm.
func ButtonSVG(label, theme string) string { return ArmSVG(label, theme, 0) }

// Arm returns a clickable signpost arm linking to url, as markdown. Use
// n = 0, 1, 2… for the arms of one signpost. It panics if url fails
// CheckURL.
func Arm(label, url, theme string, n int) string {
	if ok, reason := CheckURL(url); !ok {
		panic("linkcard: " + reason)
	}
	return "[" + Image(label, ArmSVG(label, theme, n)) + "](" + url + ")"
}

// Button returns a single clickable arm (see Arm).
func Button(label, url, theme string) string { return Arm(label, url, theme, 0) }

// MiniCardSVG draws a profile as a small wooden plaque (gnome, painted
// name, handle and a short note) for lists of pages. Its proportions stay
// legible at half width, in gnoweb columns. It returns a standalone SVG.
func MiniCardSVG(p Profile) string {
	t := GetTheme(p.Theme)
	name := p.Name
	if name == "" {
		name = p.Handle
	}
	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="400" height="104" viewBox="0 0 400 104" font-family="` + t.Font + `">`)
	b.WriteString(`<defs><linearGradient id="m" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="` + t.BgFrom +
		`"/><stop offset="1" stop-color="` + t.BgTo + `"/></linearGradient>` + grainFilter("mg", p.Handle, "0.01 0.3") +
		`<clipPath id="mc"><rect x="3" y="3" width="394" height="96" rx="14"/></clipPath></defs>`)
	b.WriteString(`<rect x="5" y="6" width="394" height="96" rx="14" fill="#000" fill-opacity="0.3"/>` +
		`<rect x="3" y="3" width="394" height="96" rx="14" fill="url(#m)"/>` +
		`<rect x="3" y="3" width="394" height="96" fill="#000" filter="url(#mg)" opacity="0.2" clip-path="url(#mc)"/>` +
		`<rect x="3.5" y="3.5" width="393" height="95" rx="13.5" fill="none" stroke="#000" stroke-opacity="0.45"/>` +
		`<rect x="11" y="11" width="378" height="80" rx="9" fill="none" stroke="#fff" stroke-opacity="0.14"/>`)
	b.WriteString(`<circle cx="52" cy="51" r="36" fill="` + t.Accent + `" fill-opacity="0.16" stroke="` + t.Accent + `" stroke-width="2.5"/>` +
		`<g transform="translate(18 17) scale(0.567)">` + gnomeShapes(Traits(p.AvatarSeed)) + `</g>`)
	b.WriteString(`<text x="102" y="42" font-family="` + t.Display + `" font-size="22" font-weight="700" fill="` + t.Text + `">` +
		EscapeXML(Truncate(name, 22)) + `</text>`)
	b.WriteString(`<text x="102" y="62" font-size="11" letter-spacing="2" font-weight="700" fill="` + t.Accent + `">@` +
		EscapeXML(strings.ToUpper(Truncate(p.Handle, 24))) + `</text>`)
	note := p.Badge
	if p.Bio != "" {
		if note != "" {
			note += " · "
		}
		note += p.Bio
	}
	if note != "" {
		b.WriteString(`<text x="102" y="82" font-size="13" fill="` + t.Muted + `">` + EscapeXML(Truncate(note, 40)) + `</text>`)
	}
	b.WriteString(nail(380, 20))
	b.WriteString(`</svg>`)
	return b.String()
}

// MiniCard returns a one-line profile card linking to url, as markdown.
// It panics if url fails CheckURL.
func MiniCard(p Profile, url string) string {
	if ok, reason := CheckURL(url); !ok {
		panic("linkcard: " + reason)
	}
	return "[" + Image(p.Name+" @"+p.Handle, MiniCardSVG(p)) + "](" + url + ")"
}

// Swatch returns a small preview of a theme as a markdown image.
func Swatch(theme string) string {
	t := GetTheme(theme)
	svgDoc := `<svg xmlns="http://www.w3.org/2000/svg" width="200" height="72" viewBox="0 0 200 72" font-family="` + t.Font + `">` +
		`<defs><linearGradient id="g" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="` + t.BgFrom +
		`"/><stop offset="1" stop-color="` + t.BgTo + `"/></linearGradient></defs>` +
		`<rect width="200" height="72" rx="12" fill="url(#g)"/>` +
		`<text x="16" y="30" font-size="16" font-weight="700" fill="` + t.Text + `">` + EscapeXML(t.Title) + `</text>` +
		`<rect x="16" y="42" width="168" height="18" rx="6" fill="` + t.ButtonBg + `"/></svg>`
	return Image(t.Title+" theme", svgDoc)
}

// wrap splits s into at most maxLines lines of about width runes, breaking
// on spaces, and marks the last line with an ellipsis if text was cut.
func wrap(s string, width, maxLines int) []string {
	words := strings.Fields(s)
	var lines []string
	line := ""
	for _, w := range words {
		if len([]rune(w)) > width {
			w = Truncate(w, width)
		}
		switch {
		case line == "":
			line = w
		case len([]rune(line))+1+len([]rune(w)) <= width:
			line += " " + w
		default:
			lines = append(lines, line)
			line = w
		}
		if len(lines) == maxLines {
			// A word is still pending, so the bio did not fit.
			lines[maxLines-1] = Truncate(lines[maxLines-1]+" …", width)
			return lines
		}
	}
	if line != "" {
		lines = append(lines, line)
	}
	if len(lines) > maxLines {
		lines = lines[:maxLines]
	}
	return lines
}
