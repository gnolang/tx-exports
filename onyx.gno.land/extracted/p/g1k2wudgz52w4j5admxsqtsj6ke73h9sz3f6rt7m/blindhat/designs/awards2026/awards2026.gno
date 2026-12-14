package awards2026

import (
	"crypto/sha256"
	"strings"

	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/blindhat/ornament/v1"
)

// ID is the design's id in the realm's designs list.
const ID = "awards-2026"

// Ribbon, ribbon stripe, medal rings a and b, accent.
var palettes = [][5]string{
	{"#ff2d55", "#ffffff", "#111111", "#f5f5f5", "#ffd400"},
	{"#2747ff", "#9ff3ff", "#0b1b3a", "#e8f6ff", "#ff4d8d"},
	{"#00c2a8", "#1d1d1d", "#1d1d1d", "#f5f5f5", "#ff1d58"},
	{"#7a00ff", "#00f5d4", "#0b0016", "#f2ecff", "#d4ff00"},
	{"#ff6b00", "#1b1b3a", "#1b1b3a", "#fff3e0", "#00f5ff"},
}

func itoa(n int) string { return ornament.Itoa(n) }

// kind is what an award shows, and which fact counts its pips.
type kind struct {
	label, fact string
}

func kindOf(in ornament.Input) kind {
	switch in.Award {
	case "first-round":
		return kind{"FIRST ROUND", "kept"}
	case "detective":
		return kind{"DETECTIVE", "detective"}
	case "watchdog":
		return kind{"WATCHDOG", "watchdog"}
	case "host":
		return kind{"HOST", "hosted"}
	case "spark":
		return kind{"SPARK", "spark"}
	}
	// An award this design does not know: a burst, its label from the realm, and the kept count.
	return kind{in.Title, "kept"}
}

func emblem(award string, cx, cy int, ink string) string {
	switch award {
	case "first-round":
		return ornament.Dot(cx, cy+4, 14, ink, "") + `<rect x="` + itoa(cx-5) + `" y="` + itoa(cy-16) + `" width="10" height="7" rx="2" fill="` + ink + `"/>` + ornament.Dot(cx, cy-20, 3, "none", ` stroke="`+ink+`" stroke-width="2"`)
	case "detective":
		return ornament.Dot(cx-4, cy-4, 12, "none", ` stroke="`+ink+`" stroke-width="5"`) + `<path d="M` + itoa(cx+5) + " " + itoa(cy+5) + "L" + itoa(cx+16) + " " + itoa(cy+16) + `" stroke="` + ink + `" stroke-width="7" stroke-linecap="round"/>`
	case "watchdog":
		return `<path d="M` + itoa(cx-20) + " " + itoa(cy) + "Q" + itoa(cx) + " " + itoa(cy-18) + " " + itoa(cx+20) + " " + itoa(cy) + "Q" + itoa(cx) + " " + itoa(cy+18) + " " + itoa(cx-20) + " " + itoa(cy) + `Z" fill="none" stroke="` + ink + `" stroke-width="4"/>` + ornament.Dot(cx, cy, 6, ink, "")
	case "host":
		return `<path d="` + ornament.StarPath(cx, cy, 20, 9) + `" fill="` + ink + `"/>`
	case "spark":
		return `<path d="M` + itoa(cx+4) + " " + itoa(cy-22) + "L" + itoa(cx-12) + " " + itoa(cy+3) + "L" + itoa(cx-1) + " " + itoa(cy+3) + "L" + itoa(cx-5) + " " + itoa(cy+22) + "L" + itoa(cx+12) + " " + itoa(cy-4) + "L" + itoa(cx+1) + " " + itoa(cy-4) + `Z" fill="` + ink + `"/>`
	}
	return `<path d="` + ornament.StarPath(cx, cy, 20, 12) + `" fill="` + ink + `"/>` + ornament.Dot(cx, cy, 6, ink, "")
}

type traits struct {
	palette int
	rings   int
	ini     string
	id      string
}

func pick(in ornament.Input) traits {
	// The award key picks the colours, so every Detective medal matches; the seed varies the rings.
	t := traits{palette: ornament.NewRand("family", in.RoundSeed).Int(len(palettes))}
	r := ornament.NewRand("ornament", in.Seed)
	t.rings = 5 + r.Int(4)
	t.ini = ornament.Initials(in.Name)
	h := sha256.Sum256(in.Seed)
	t.id = "a" + ornament.HexPrefix(h[:], 4)
	if in.Bare {
		t.id += "b"
	}
	return t
}

// Themes lists the themes a host can pick: none, for awards.
func Themes() []ornament.Theme { return nil }

// Render draws the medal as one SVG string.
func Render(in ornament.Input) string {
	t := pick(in)
	k := kindOf(in)
	p := palettes[t.palette]
	ribbon, stripe, a, b, accent := p[0], p[1], p[2], p[3], p[4]
	cx, cy := 120, 170
	id := t.id
	var o strings.Builder
	o.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 240 300" width="240" height="300">`)
	o.WriteString(`<defs><clipPath id="` + id + `c"><circle cx="` + itoa(cx) + `" cy="` + itoa(cy) + `" r="70"/></clipPath>`)
	o.WriteString(`<radialGradient id="` + id + `h" cx="34%" cy="30%" r="75%"><stop offset="0" stop-color="#fff" stop-opacity=".45"/><stop offset=".35" stop-color="#fff" stop-opacity="0"/><stop offset="1" stop-color="#000" stop-opacity=".35"/></radialGradient>`)
	o.WriteString(`<linearGradient id="` + id + `m" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#7a5200"/><stop offset=".4" stop-color="#e9c46a"/><stop offset=".55" stop-color="#fffbe6"/><stop offset=".7" stop-color="#e9c46a"/><stop offset="1" stop-color="#8a6412"/></linearGradient></defs>`)
	if !in.Bare {
		o.WriteString(`<rect width="240" height="300" rx="18" fill="#101018"/>`)
	}
	// The ribbon, in a V, with a stripe down each side.
	o.WriteString(`<path d="M70 0L106 0L134 108L98 108Z" fill="` + ribbon + `"/><path d="M170 0L134 0L106 108L142 108Z" fill="` + ribbon + `"/>`)
	o.WriteString(`<path d="M85 0L92 0L120 108L113 108Z" fill="` + stripe + `"/><path d="M155 0L148 0L120 108L127 108Z" fill="` + stripe + `"/>`)
	// The medal: a gold rim, then op-art rings that drift with the seed.
	o.WriteString(ornament.Dot(cx, cy, 80, "url(#"+id+"m)", "") + ornament.Dot(cx, cy, 80, "none", ` stroke="#5a3d00" stroke-width="1.5"`))
	o.WriteString(`<g clip-path="url(#` + id + `c)">` + `<rect x="40" y="90" width="160" height="160" fill="` + b + `"/>`)
	r := ornament.NewRand("rings", in.Seed)
	dx := r.Int(21) - 10
	dy := r.Int(21) - 10
	w := 70 / t.rings
	for i, rad := 0, 70; rad > 30; i, rad = i+1, rad-w {
		fill := b
		if i%2 == 0 {
			fill = a
		}
		o.WriteString(ornament.Dot(cx+dx*(70-rad)/70, cy+dy*(70-rad)/70, rad, fill, ""))
	}
	o.WriteString(ornament.Dot(cx, cy, 30, a, "") + ornament.Dot(cx, cy, 30, "none", ` stroke="`+accent+`" stroke-width="3"`))
	o.WriteString(emblem(in.Award, cx, cy, accent))
	o.WriteString(`<rect x="40" y="90" width="160" height="160" fill="url(#` + id + `h)"/></g>`)
	// One pip on the rim for each time the owner did the thing, up to twenty.
	pips := in.FactOf(k.fact)
	if pips > 20 {
		pips = 20
	}
	for j := 0; j < pips; j++ {
		x, y := ornament.Pt(cx, cy, 75, j)
		o.WriteString(ornament.Dot(x, y, 4, accent, ` stroke="#3d2a00" stroke-width="1"`))
	}
	// The owner's initials on a tab under the medal.
	if t.ini != "" {
		o.WriteString(`<rect x="` + itoa(cx-22) + `" y="` + itoa(cy+84) + `" width="44" height="20" rx="10" fill="` + ribbon + `"/>`)
		o.WriteString(ornament.StrokeText(t.ini, cx, cy+88, 2, stripe, "2", ""))
	}
	if !in.Bare {
		o.WriteString(`<g transform="translate(120 280) scale(.65)">` + ornament.StrokeText(k.label, 0, 0, 2, "#f5f5f5", "2", "") + `</g>`)
	}
	o.WriteString(`</svg>`)
	return o.String()
}

// Traits lists the medal's metadata attributes.
func Traits(in ornament.Input) []ornament.Attribute {
	t := pick(in)
	return []ornament.Attribute{
		{Key: "Design", Value: ID},
		{Key: "Award", Value: in.Award},
		{Key: "Palette", Value: itoa(t.palette + 1)},
		{Key: "Rings", Value: itoa(t.rings)},
	}
}
