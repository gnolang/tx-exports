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
	CardWidth    = 640
	CardHeight   = 220
	ButtonWidth  = 640
	ButtonHeight = 52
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

// CardSVG returns the profile card as a standalone SVG document.
func CardSVG(p Profile) string {
	t := GetTheme(p.Theme)
	w, h := itoa(CardWidth), itoa(CardHeight)
	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="` + w + `" height="` + h +
		`" viewBox="0 0 ` + w + ` ` + h + `" font-family="` + t.Font + `">`)
	b.WriteString(`<defs><linearGradient id="bg" x1="0" y1="0" x2="1" y2="1">` +
		`<stop offset="0" stop-color="` + t.BgFrom + `"/><stop offset="1" stop-color="` + t.BgTo + `"/>` +
		`</linearGradient></defs>`)
	b.WriteString(`<rect width="` + w + `" height="` + h + `" rx="22" fill="url(#bg)"/>`)
	b.WriteString(`<rect x="6" y="6" width="` + itoa(CardWidth-12) + `" height="` + itoa(CardHeight-12) +
		`" rx="18" fill="none" stroke="` + t.Accent + `" stroke-opacity="0.35" stroke-width="2"/>`)
	// Avatar, scaled from its 120x120 box to 150x150.
	b.WriteString(`<g transform="translate(34 35) scale(1.25)">` + gnomeShapes(Traits(p.AvatarSeed)) + `</g>`)

	name := p.Name
	if name == "" {
		name = p.Handle
	}
	x := "214"
	b.WriteString(`<text x="` + x + `" y="78" font-size="32" font-weight="700" fill="` + t.Text + `">` +
		EscapeXML(Truncate(name, 24)) + `</text>`)
	b.WriteString(`<text x="` + x + `" y="108" font-size="18" fill="` + t.Accent + `">@` +
		EscapeXML(Truncate(p.Handle, 30)) + `</text>`)
	lines := wrap(p.Bio, 44, 2)
	for i, line := range lines {
		y := itoa(int64(142 + i*24))
		b.WriteString(`<text x="` + x + `" y="` + y + `" font-size="17" fill="` + t.Muted + `">` +
			EscapeXML(line) + `</text>`)
	}
	if p.Badge != "" {
		b.WriteString(`<text x="` + x + `" y="196" font-size="14" fill="` + t.Accent + `">` +
			EscapeXML(Truncate(p.Badge, 60)) + `</text>`)
	}
	b.WriteString(`</svg>`)
	return b.String()
}

// Card returns the profile card as a markdown image.
func Card(p Profile) string {
	alt := p.Name
	if alt == "" {
		alt = p.Handle
	}
	return Image(alt+" on Signpost", CardSVG(p))
}

// ButtonSVG returns a themed link button as a standalone SVG document.
func ButtonSVG(label, theme string) string {
	t := GetTheme(theme)
	w, h := itoa(ButtonWidth), itoa(ButtonHeight)
	return `<svg xmlns="http://www.w3.org/2000/svg" width="` + w + `" height="` + h +
		`" viewBox="0 0 ` + w + ` ` + h + `" font-family="` + t.Font + `">` +
		`<rect x="1" y="1" width="` + itoa(ButtonWidth-2) + `" height="` + itoa(ButtonHeight-2) +
		`" rx="14" fill="` + t.ButtonBg + `"/>` +
		`<text x="` + itoa(ButtonWidth/2) + `" y="` + itoa(ButtonHeight/2+6) +
		`" font-size="18" font-weight="600" text-anchor="middle" fill="` + t.ButtonFg + `">` +
		EscapeXML(Truncate(label, 48)) + `</text></svg>`
}

// Button returns a clickable themed button pointing at url, as markdown.
// It panics if url fails CheckURL: validate links when they are saved.
func Button(label, url, theme string) string {
	if ok, reason := CheckURL(url); !ok {
		panic("linkcard: " + reason)
	}
	return "[" + Image(label, ButtonSVG(label, theme)) + "](" + url + ")"
}

// MiniCardSVG returns a one-line card (gnome, name, handle, a short note)
// for lists of profiles, as a standalone SVG document.
func MiniCardSVG(p Profile) string {
	t := GetTheme(p.Theme)
	name := p.Name
	if name == "" {
		name = p.Handle
	}
	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="640" height="72" viewBox="0 0 640 72" font-family="` + t.Font + `">`)
	b.WriteString(`<defs><linearGradient id="m" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="` + t.BgFrom +
		`"/><stop offset="1" stop-color="` + t.BgTo + `"/></linearGradient></defs>`)
	b.WriteString(`<rect x="1" y="1" width="638" height="70" rx="16" fill="url(#m)"/>`)
	b.WriteString(`<g transform="translate(12 8) scale(0.4667)">` + gnomeShapes(Traits(p.AvatarSeed)) + `</g>`)
	b.WriteString(`<text x="84" y="32" font-size="19" font-weight="700" fill="` + t.Text + `">` + EscapeXML(Truncate(name, 28)) +
		` <tspan font-size="15" font-weight="400" fill="` + t.Accent + `">@` + EscapeXML(Truncate(p.Handle, 24)) + `</tspan></text>`)
	note := p.Badge
	if p.Bio != "" {
		if note != "" {
			note += " · "
		}
		note += p.Bio
	}
	if note != "" {
		b.WriteString(`<text x="84" y="55" font-size="14" fill="` + t.Muted + `">` + EscapeXML(Truncate(note, 66)) + `</text>`)
	}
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
	cur := ""
	for _, w := range words {
		if len([]rune(w)) > width {
			w = Truncate(w, width)
		}
		switch {
		case cur == "":
			cur = w
		case len([]rune(cur))+1+len([]rune(w)) <= width:
			cur += " " + w
		default:
			lines = append(lines, cur)
			cur = w
		}
		if len(lines) == maxLines {
			// A word is still pending, so the bio did not fit.
			lines[maxLines-1] = Truncate(lines[maxLines-1]+" …", width)
			return lines
		}
	}
	if cur != "" {
		lines = append(lines, cur)
	}
	if len(lines) > maxLines {
		lines = lines[:maxLines]
	}
	return lines
}
