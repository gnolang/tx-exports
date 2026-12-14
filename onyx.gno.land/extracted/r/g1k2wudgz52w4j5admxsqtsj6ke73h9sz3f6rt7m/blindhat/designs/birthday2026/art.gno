package birthday2026

import (
	"crypto/sha256"
	"strings"

	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/blindhat/ornament/v1"
)

// ID is the design's id in the blindhat realm's designs list.
const ID = "birthday-2026"

type family struct {
	key, name, bg, ink string
	balloons           []string
}

var families = []family{
	{"party", "Party", "#fff5e6", "#3a1d5c", []string{"#ff3b5c", "#ffb800", "#00b3a4", "#5b4bff"}},
	{"pastel", "Pastel", "#f3f0ff", "#4a3f6b", []string{"#ffb3c7", "#a5e3d8", "#ffe29a", "#c3b5ff"}},
	{"night", "Night", "#141428", "#ffe29a", []string{"#ff4d8d", "#00e0c6", "#ffd400", "#9b7bff"}},
}

var patterns = []string{"plain", "stripes", "dots"}

// About 1 in 45 gold, out of 65,536; birthdays have no glass.
const goldBelow = 131 + 1311

func itoa(n int) string { return ornament.Itoa(n) }

// themes lists the themes a host can pick, in order.
func themes() []ornament.Theme {
	out := make([]ornament.Theme, len(families))
	for i, f := range families {
		out[i] = ornament.Theme{Key: f.key, Name: f.name}
	}
	return out
}

type traits struct {
	family  family
	gold    bool
	count   int
	colour  int
	pattern string
	ini     string
	id      string
}

func familyOf(in ornament.Input) family {
	for _, f := range families {
		if f.key == in.Theme {
			return f
		}
	}
	return families[ornament.NewRand("family", in.RoundSeed).Int(len(families))]
}

func pick(in ornament.Input) traits {
	f := familyOf(in)
	r := ornament.NewRand("ornament", in.Seed)
	t := traits{family: f}
	t.gold = r.U16() < goldBelow
	t.count = 1 + r.Int(3)
	t.colour = r.Int(len(f.balloons))
	t.pattern = patterns[r.Int(len(patterns))]
	t.ini = ornament.Initials(in.Name)
	h := sha256.Sum256(in.Seed)
	t.id = "b" + ornament.HexPrefix(h[:], 4)
	if in.Bare {
		t.id += "b"
	}
	return t
}

func balloon(cx, cy, rx, ry int, fill string) string {
	return `<path d="M` + itoa(cx) + " " + itoa(cy+ry) + "C" + itoa(cx-rx) + " " + itoa(cy+ry-ry/4) + " " + itoa(cx-rx) + " " + itoa(cy-ry) + " " + itoa(cx) + " " + itoa(cy-ry) + "C" + itoa(cx+rx) + " " + itoa(cy-ry) + " " + itoa(cx+rx) + " " + itoa(cy+ry-ry/4) + " " + itoa(cx) + " " + itoa(cy+ry) + `Z" fill="` + fill + `"/><path d="M` + itoa(cx-5) + " " + itoa(cy+ry+6) + "L" + itoa(cx) + " " + itoa(cy+ry-1) + "L" + itoa(cx+5) + " " + itoa(cy+ry+6) + `Z" fill="` + fill + `"/>`
}

// draw draws the keepsake as one SVG string.
func draw(in ornament.Input) string {
	t := pick(in)
	f := t.family
	id := t.id
	main := f.balloons[t.colour]
	if t.gold {
		main = "url(#" + id + "g)"
	}
	var o strings.Builder
	o.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 240 300" width="240" height="300">`)
	o.WriteString(`<defs><clipPath id="` + id + `c"><path d="M120 200C66 194 66 60 120 60C174 60 174 194 120 200Z"/></clipPath>`)
	o.WriteString(`<radialGradient id="` + id + `h" cx="34%" cy="28%" r="70%"><stop offset="0" stop-color="#fff" stop-opacity=".6"/><stop offset=".3" stop-color="#fff" stop-opacity="0"/><stop offset="1" stop-color="#000" stop-opacity=".25"/></radialGradient>`)
	if t.gold {
		o.WriteString(`<linearGradient id="` + id + `g" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#7a5200"/><stop offset=".45" stop-color="#e9c46a"/><stop offset=".6" stop-color="#fff4cc"/><stop offset="1" stop-color="#8a6412"/></linearGradient>`)
	}
	o.WriteString(`</defs>`)
	if !in.Bare {
		o.WriteString(`<rect width="240" height="300" rx="18" fill="` + f.bg + `"/>`)
		cr := ornament.NewRand("confetti", in.Seed)
		for i := 0; i < 24; i++ {
			x := cr.Int(240)
			y := cr.Int(300)
			w := 3 + cr.Int(4)
			fill := f.balloons[cr.Int(len(f.balloons))]
			a := cr.Int(180)
			o.WriteString(`<rect x="` + itoa(x) + `" y="` + itoa(y) + `" width="` + itoa(w) + `" height="3" fill="` + fill + `" transform="rotate(` + itoa(a) + " " + itoa(x) + " " + itoa(y) + `)"/>`)
		}
	}
	// Strings, then the smaller balloons behind the main one.
	o.WriteString(`<path d="M120 207C112 226 128 240 120 262" stroke="` + f.ink + `" stroke-width="1.5" fill="none"/>`)
	n := len(f.balloons)
	if t.count > 1 {
		o.WriteString(`<path d="M62 150C70 190 100 230 120 262" stroke="` + f.ink + `" stroke-width="1.2" fill="none"/>` + balloon(62, 112, 30, 38, f.balloons[(t.colour+1)%n]))
	}
	if t.count > 2 {
		o.WriteString(`<path d="M180 160C170 200 140 230 120 262" stroke="` + f.ink + `" stroke-width="1.2" fill="none"/>` + balloon(180, 124, 28, 34, f.balloons[(t.colour+2)%n]))
	}
	o.WriteString(balloon(120, 130, 54, 70, main))
	o.WriteString(`<g clip-path="url(#` + id + `c)">`)
	if t.pattern == "stripes" {
		for y := 76; y < 200; y += 28 {
			o.WriteString(ornament.CurvedBand(y, 10, 6, "#ffffff", ` opacity=".55"`))
		}
	}
	if t.pattern == "dots" {
		for y, row := 74, 0; y < 200; y, row = y+18, row+1 {
			x0 := 79
			if row%2 == 0 {
				x0 = 70
			}
			for x := x0; x < 180; x += 18 {
				o.WriteString(ornament.Dot(x, y, 4, "#ffffff", ` opacity=".5"`))
			}
		}
	}
	if t.ini != "" {
		s := 5
		if len([]rune(t.ini)) == 1 {
			s = 6
		}
		o.WriteString(ornament.StrokeText(t.ini, 120, 112, s, "#ffffff", "4", ""))
	}
	o.WriteString(`<rect x="60" y="56" width="120" height="150" fill="url(#` + id + `h)"/></g>`)
	o.WriteString(`<path d="M112 262L120 256L128 262L120 268Z" fill="` + f.balloons[t.colour] + `"/>`)
	if !in.Bare {
		o.WriteString(`<g transform="translate(120 280) scale(.65)">` + ornament.StrokeText("HAPPY BIRTHDAY", 0, 0, 2, f.ink, "2", "") + `</g>`)
	}
	o.WriteString(`</svg>`)
	return o.String()
}

// traitsOf lists the keepsake's metadata attributes.
func traitsOf(in ornament.Input) []ornament.Attribute {
	t := pick(in)
	finish := "matte"
	if t.gold {
		finish = "gold"
	}
	return []ornament.Attribute{
		{Key: "Design", Value: ID},
		{Key: "Finish", Value: finish},
		{Key: "Theme", Value: t.family.name},
		{Key: "Balloons", Value: itoa(t.count)},
		{Key: "Pattern", Value: t.pattern},
	}
}
