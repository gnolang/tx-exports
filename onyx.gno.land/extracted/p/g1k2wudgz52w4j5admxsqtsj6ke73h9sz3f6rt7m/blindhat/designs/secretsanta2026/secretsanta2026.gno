package secretsanta2026

import (
	"crypto/sha256"
	"strings"

	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/blindhat/ornament/v1"
)

// ID is the design's id in the realm's designs list.
const ID = "secret-santa-2026"

// pal is two pattern colours, the neon accent, a light and a dark.
type pal [5]string

type family struct {
	key, name, bg, ink string
	pals               []pal
}

// The host picks one of these as the round's theme; "Surprise us" lets the round seed pick.
var families = []family{
	{"mono", "Mono", "#f2f2f2", "#111111", []pal{
		{"#111111", "#f5f5f5", "#ff2d55", "#ffffff", "#000000"},
		{"#f5f5f5", "#111111", "#00e0c6", "#ffffff", "#000000"},
		{"#111111", "#f5f5f5", "#ffd400", "#ffffff", "#000000"},
	}},
	{"acid", "Acid", "#0a0a0a", "#d4ff00", []pal{
		{"#ff3cac", "#2b86c5", "#d4ff00", "#ffffff", "#14001f"},
		{"#7a00ff", "#00f5d4", "#ff006e", "#ffffff", "#0b0016"},
		{"#ff6b00", "#1b1b3a", "#00f5ff", "#ffffff", "#000000"},
	}},
	{"pop", "Pop", "#ffe600", "#0049b7", []pal{
		{"#ff1d58", "#0049b7", "#ffffff", "#ffffff", "#00163a"},
		{"#0049b7", "#ffffff", "#ff1d58", "#ffffff", "#00163a"},
		{"#00c2a8", "#1d1d1d", "#ff1d58", "#ffffff", "#000000"},
	}},
	{"ice", "Ice", "#0b1b3a", "#9ff3ff", []pal{
		{"#e8f6ff", "#2747ff", "#ff4d8d", "#ffffff", "#071233"},
		{"#2747ff", "#9ff3ff", "#ffffff", "#ffffff", "#071233"},
		{"#9ff3ff", "#3b0a8f", "#ff4d8d", "#ffffff", "#12002e"},
	}},
}

// Gold draws its pattern in a metal gradient on near-black.
var goldPal = pal{"", "#1b1405", "#fff1b8", "#fff4cc", "#000000"}

type shape struct {
	name, d      string
	top, cy, bot int
}

// Silhouettes in a 240 x 300 card. Bodies sit between y 82 and 280; top is where the cap sits.
var shapes = []shape{
	{"round", `<circle cx="120" cy="170" r="76"/>`, 94, 170, 246},
	{"disc", `<ellipse cx="120" cy="166" rx="86" ry="62"/>`, 104, 166, 228},
	{"onion", "M120 90C138 112 196 126 196 178C196 228 156 252 120 252C84 252 44 228 44 178C44 126 102 112 120 90Z", 92, 182, 252},
	{"teardrop", "M120 94C168 94 196 130 196 168C196 210 150 236 120 270C90 236 44 210 44 168C44 130 72 94 120 94Z", 94, 166, 270},
	{"finial", "M120 94C158 94 180 122 178 156C176 194 148 214 136 238L120 274L104 238C92 214 64 194 62 156C60 122 82 94 120 94Z", 94, 158, 274},
	{"bell", "M120 94C152 94 162 120 164 150C166 190 178 212 198 232C202 240 196 246 186 246L54 246C44 246 38 240 42 232C62 212 74 190 76 150C78 120 88 94 120 94Z", 94, 176, 246},
	{"star", ornament.StarPath(120, 176, 94, 48), 82, 176, 252},
	{"icicle", "M120 94C148 94 162 110 160 132C158 160 142 190 134 226L120 278L106 226C98 190 82 160 80 132C78 110 92 94 120 94Z", 94, 140, 278},
	{"lantern", "M92 96L148 96C172 96 186 118 186 142L186 204C186 230 172 250 148 250L92 250C68 250 54 230 54 204L54 142C54 118 68 96 92 96Z", 96, 173, 250},
	{"egg", "M120 94C160 94 186 142 186 186C186 228 158 254 120 254C82 254 54 228 54 186C54 142 80 94 120 94Z", 94, 184, 254},
	{"dome", "M120 84C124 100 150 110 168 130C190 152 192 196 172 222C160 240 140 248 120 248C100 248 80 240 68 222C48 196 50 152 72 130C90 110 116 100 120 84Z", 86, 180, 248},
}

func shapeEl(s shape, attrs string) string {
	if s.d[0] == '<' {
		return s.d[:len(s.d)-2] + " " + attrs + "/>"
	}
	return `<path d="` + s.d + `" ` + attrs + `/>`
}

var (
	patterns = []string{"rings", "checks", "meridians", "ripples", "waves"}
	caps     = []string{"ridged", "crown", "dome"}
)

// About 1 in 500 glass and 1 in 50 gold, out of 65,536.
const (
	glassBelow = 131
	goldBelow  = 131 + 1311
)

// Themes lists the themes a host can pick, in order.
func Themes() []ornament.Theme {
	out := make([]ornament.Theme, len(families))
	for i, f := range families {
		out[i] = ornament.Theme{Key: f.key, Name: f.name}
	}
	return out
}

type traits struct {
	family  family
	palette int
	p       pal
	finish  string
	shape   shape
	cap     string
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
	roll := r.U16()
	finish := "matte"
	if roll < glassBelow {
		finish = "glass"
	} else if roll < goldBelow {
		finish = "gold"
	}
	t := traits{family: f, finish: finish}
	t.shape = shapes[r.Int(len(shapes))]
	t.palette = r.Int(len(f.pals))
	t.cap = caps[r.Int(len(caps))]
	t.pattern = patterns[r.Int(len(patterns))]
	t.p = f.pals[t.palette]
	if finish == "gold" {
		t.p = goldPal
	}
	t.ini = ornament.Initials(in.Name)
	h := sha256.Sum256(in.Seed)
	t.id = "o" + ornament.HexPrefix(h[:], 4)
	if in.Bare {
		t.id += "b"
	}
	return t
}

func abs(n int) int {
	if n < 0 {
		return -n
	}
	return n
}

func itoa(n int) string { return ornament.Itoa(n) }

// pattern is the body's pattern, filled with a and b, in a 240 x 300 box clipped to the silhouette.
func pattern(o *strings.Builder, t traits, in ornament.Input, a, b, neon string) {
	cx := 120
	cy := t.shape.cy
	pr := ornament.NewRand("pattern", in.Seed)
	// The name sets the rhythm, so everyone with the same initials shares a stripe width.
	var nr *ornament.Rand
	if t.ini != "" {
		h := sha256.Sum256([]byte(t.ini))
		nr = ornament.NewRand("name", h[:])
	} else {
		nr = ornament.NewRand("rhythm", in.Seed)
	}
	w := 8 + 2*nr.Int(4)
	switch t.pattern {
	case "rings":
		// Eccentric rings: the centre drifts as the rings shrink, which reads as a bulge.
		dx := pr.Int(31) - 15
		dy := pr.Int(31) - 15
		for k, rad := 0, 150; rad > 4; k, rad = k+1, rad-w {
			fill := a
			if k%2 == 1 {
				fill = b
			}
			o.WriteString(ornament.Dot(cx+dx*(150-rad)/150, cy+dy*(150-rad)/150, rad, fill, ""))
		}
	case "checks":
		// Polar checks, each ring turned a little more.
		twist := pr.Int(3)
		for ring, ro := 0, 140; ro > 10; ring, ro = ring+1, ro-w-4 {
			ri := ro - w - 4
			if ri < 0 {
				ri = 0
			}
			for j := 0; j < 20; j++ {
				if (j+ring)%2 == 1 {
					continue
				}
				s := j + ring*twist
				x1, y1 := ornament.Pt(cx, cy, ro, s)
				x2, y2 := ornament.Pt(cx, cy, ro, s+1)
				x3, y3 := ornament.Pt(cx, cy, ri, s+1)
				x4, y4 := ornament.Pt(cx, cy, ri, s)
				o.WriteString(`<path d="M` + itoa(x1) + " " + itoa(y1) + "A" + itoa(ro) + " " + itoa(ro) + " 0 0 1 " + itoa(x2) + " " + itoa(y2) + "L" + itoa(x3) + " " + itoa(y3) + "A" + itoa(ri) + " " + itoa(ri) + " 0 0 0 " + itoa(x4) + " " + itoa(y4) + `Z" fill="` + a + `"/>`)
			}
		}
	case "meridians":
		// Stripes that bend round the body, crossed by faint latitudes for a woven moiré.
		n := 7 + pr.Int(4)
		step := 240 / n
		for k := -n; k <= n; k += 2 {
			o.WriteString(`<path d="M120 ` + itoa(t.shape.top-20) + "Q" + itoa(cx+k*step) + " " + itoa(cy) + " 120 " + itoa(t.shape.bot+20) + "Q" + itoa(cx+(k+1)*step) + " " + itoa(cy) + " 120 " + itoa(t.shape.top-20) + `Z" fill="` + a + `"/>`)
		}
		for y := t.shape.top + 10; y < t.shape.bot; y += 2 * w {
			o.WriteString(ornament.CurvedBand(y, w, 10, neon, ` opacity=".3"`))
		}
	case "ripples":
		// Zigzag rings.
		amp := 4 + pr.Int(5)
		for k, rad := 0, 140; rad > 8; k, rad = k+1, rad-w {
			o.WriteString(`<path d="`)
			for j := 0; j < 20; j++ {
				rr := rad - amp
				if j%2 == 1 {
					rr = rad + amp
				}
				x, y := ornament.Pt(cx, cy, rr, j+k)
				if j == 0 {
					o.WriteString("M")
				} else {
					o.WriteString("L")
				}
				o.WriteString(itoa(x) + " " + itoa(y))
			}
			fill := a
			if k%2 == 1 {
				fill = b
			}
			o.WriteString(`Z" fill="` + fill + `"/>`)
		}
	default:
		// Waves that swell towards the middle of the body.
		amp := 8 + pr.Int(7)
		l := 24 + 4*pr.Int(3)
		for y := t.shape.top - 6; y < t.shape.bot+w; y += 2 * w {
			h := amp - amp*abs(y-cy)/100
			if h < 2 {
				h = 2
			}
			o.WriteString(`<path d="M` + itoa(-l) + " " + itoa(y) + "Q" + itoa(-(l / 2)) + " " + itoa(y-h) + " 0 " + itoa(y))
			for x := l; x <= 240+l; x += l {
				o.WriteString("T" + itoa(x) + " " + itoa(y))
			}
			o.WriteString(`" stroke="` + a + `" stroke-width="` + itoa(w) + `" fill="none"/>`)
		}
	}
}

func drawCap(o *strings.Builder, t traits, in ornament.Input, metal string) {
	top := t.shape.top
	g := "url(#" + t.id + "m)"
	o.WriteString(`<line x1="120" y1="0" x2="120" y2="` + itoa(top-22) + `" stroke="#cfc8b8" stroke-width="1.5"/>`)
	// One bead on the thread for every keepsake kept, up to six.
	beads := in.FactOf("kept")
	if beads > 6 {
		beads = 6
	}
	for i := 0; i < beads; i++ {
		o.WriteString(ornament.Dot(120, top-31-9*i, 4, t.p[2], ` stroke="#000" stroke-width=".8"`))
	}
	// A host's ornament hangs from a neon loop.
	if in.FactOf("hosted") > 0 {
		o.WriteString(ornament.Dot(120, top-16, 7, "none", ` stroke="`+t.p[2]+`" stroke-width="4"`))
	} else {
		o.WriteString(ornament.Dot(120, top-16, 6, "none", ` stroke="`+metal+`" stroke-width="3"`))
	}
	switch t.cap {
	case "ridged":
		o.WriteString(`<rect x="104" y="` + itoa(top-11) + `" width="32" height="16" rx="3" fill="` + g + `"/>`)
		for x := 108; x < 134; x += 5 {
			o.WriteString(`<rect x="` + itoa(x) + `" y="` + itoa(top-9) + `" width="2" height="12" fill="#000" opacity=".2"/>`)
		}
	case "crown":
		o.WriteString(`<path d="M102 ` + itoa(top+4) + "L102 " + itoa(top-10) + "L109 " + itoa(top-4) + "L115 " + itoa(top-15) + "L120 " + itoa(top-6) + "L125 " + itoa(top-15) + "L131 " + itoa(top-4) + "L138 " + itoa(top-10) + "L138 " + itoa(top+4) + `Z" fill="` + g + `"/>`)
	default:
		o.WriteString(`<path d="M104 ` + itoa(top+2) + "C104 " + itoa(top-16) + " 136 " + itoa(top-16) + " 136 " + itoa(top+2) + `Z" fill="` + g + `"/><rect x="102" y="` + itoa(top-1) + `" width="36" height="6" rx="3" fill="` + g + `"/>`)
	}
}

// Charms hang from the cap on their own threads, so they stay with the ornament in a wreath.
func drawCharms(o *strings.Builder, t traits, list []string) {
	xs := []int{76, 164, 56}
	top := t.shape.top
	for i, k := range list {
		x := xs[i]
		y := top + 30 + i*8
		o.WriteString(`<path d="M120 ` + itoa(top-12) + "Q" + itoa((120+x)/2) + " " + itoa(top-20) + " " + itoa(x) + " " + itoa(y-12) + `" stroke="#e6dcc4" stroke-width="1.2" fill="none"/>`)
		switch k {
		case "detective":
			o.WriteString(ornament.Dot(x, y, 9, "#cfe8ff", ` fill-opacity=".55" stroke="#f2c14e" stroke-width="3"`) + `<path d="M` + itoa(x+6) + " " + itoa(y+6) + "L" + itoa(x+14) + " " + itoa(y+14) + `" stroke="#f2c14e" stroke-width="4.5" stroke-linecap="round"/>`)
		case "ghost":
			o.WriteString(`<path d="M` + itoa(x-9) + " " + itoa(y+11) + "L" + itoa(x-9) + " " + itoa(y) + "C" + itoa(x-9) + " " + itoa(y-13) + " " + itoa(x+9) + " " + itoa(y-13) + " " + itoa(x+9) + " " + itoa(y) + "L" + itoa(x+9) + " " + itoa(y+11) + "L" + itoa(x+5) + " " + itoa(y+7) + "L" + itoa(x) + " " + itoa(y+11) + "L" + itoa(x-5) + " " + itoa(y+7) + `Z" fill="#f4f1ff" stroke="#c9c2e8" stroke-width="1"/>` + ornament.Dot(x-3, y-1, 2, "#333", "") + ornament.Dot(x+3, y-1, 2, "#333", ""))
		case "host":
			o.WriteString(`<path d="` + ornament.StarPath(x, y, 12, 5) + `" fill="#f2c14e" stroke="#a87a00" stroke-width="1"/>`)
		}
	}
}

var sparkles = [][3]int{{52, 120, 9}, {184, 150, 6}, {170, 232, 8}, {40, 214, 5}, {196, 100, 5}}

func pick2(gold bool, yes, no string) string {
	if gold {
		return yes
	}
	return no
}

// Render draws the ornament as one SVG string.
func Render(in ornament.Input) string {
	t := pick(in)
	s := t.shape
	id := t.id
	gold := t.finish == "gold"
	glass := t.finish == "glass"
	pa, pb, neon, dark := t.p[0], t.p[1], t.p[2], t.p[4]
	metal := pick2(gold, "#c9a227", "#9c968a")
	var o strings.Builder
	o.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 240 300" width="240" height="300">`)
	o.WriteString(`<defs><clipPath id="` + id + `c">` + shapeEl(s, "") + `</clipPath>`)
	o.WriteString(`<radialGradient id="` + id + `h" cx="34%" cy="30%" r="75%"><stop offset="0" stop-color="#fff" stop-opacity="` + pick2(glass, ".7", ".5") + `"/><stop offset=".3" stop-color="#fff" stop-opacity="0"/><stop offset=".75" stop-color="#000" stop-opacity="0"/><stop offset="1" stop-color="#000" stop-opacity="` + pick2(glass, ".2", ".45") + `"/></radialGradient>`)
	o.WriteString(`<linearGradient id="` + id + `m" x1="0" x2="1"><stop offset="0" stop-color="` + pick2(gold, "#8a6412", "#6f6a5e") + `"/><stop offset=".5" stop-color="` + pick2(gold, "#fff1b8", "#e4dfd2") + `"/><stop offset="1" stop-color="` + pick2(gold, "#8a6412", "#6f6a5e") + `"/></linearGradient>`)
	if gold {
		o.WriteString(`<linearGradient id="` + id + `g" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#7a5200"/><stop offset=".35" stop-color="#e9c46a"/><stop offset=".5" stop-color="#fffbe6"/><stop offset=".65" stop-color="#e9c46a"/><stop offset="1" stop-color="#8a6412"/></linearGradient>`)
	}
	o.WriteString(`</defs>`)
	if !in.Bare {
		o.WriteString(`<rect width="240" height="300" rx="18" fill="` + t.family.bg + `"/>`)
		sr := ornament.NewRand("snow", in.Seed)
		for i := 0; i < 22; i++ {
			x := sr.Int(240)
			y := sr.Int(300)
			r := 1 + sr.Int(2)
			o.WriteString(ornament.Dot(x, y, r, t.family.ink, ` opacity=".`+itoa(2+sr.Int(4))+`"`))
		}
	}
	drawCap(&o, t, in, metal)
	if s.name == "bell" {
		o.WriteString(ornament.Dot(120, s.bot+8, 9, metal, ` stroke="#00000040" stroke-width="1"`))
	}
	o.WriteString(`<g clip-path="url(#` + id + `c)">`)
	if glass {
		// Clear glass: the pattern etched in white over a faint tint, the card showing through.
		o.WriteString(`<rect x="0" y="0" width="240" height="300" fill="` + pa + `" opacity=".25"/>`)
		o.WriteString(`<g opacity=".5">`)
		pattern(&o, t, in, "#ffffff", pa, "#ffffff")
		o.WriteString(`</g>`)
	} else {
		o.WriteString(`<rect x="0" y="0" width="240" height="300" fill="` + pb + `"/>`)
		pattern(&o, t, in, pick2(gold, "url(#"+id+"g)", pa), pb, neon)
	}
	// The neon accent: the member's initials in a target, or a bare target.
	cy := s.cy
	if t.ini != "" {
		o.WriteString(ornament.Dot(120, cy, 24, dark, "") + ornament.Dot(120, cy, 24, "none", ` stroke="`+neon+`" stroke-width="3"`))
		k := 4
		if len([]rune(t.ini)) == 1 {
			k = 6
		}
		o.WriteString(ornament.StrokeText(t.ini, 120, cy-3*k, k, neon, itoa(k), ""))
	} else {
		o.WriteString(ornament.Dot(120, cy, 10, neon, "") + ornament.Dot(120, cy, 16, "none", ` stroke="`+neon+`" stroke-width="2"`))
	}
	o.WriteString(shapeEl(s, `fill="url(#`+id+`h)"`))
	o.WriteString(`<path d="M78 ` + itoa(s.top+34) + "C86 " + itoa(s.top+20) + " 100 " + itoa(s.top+14) + " 112 " + itoa(s.top+12) + `" stroke="#fff" stroke-width="6" stroke-linecap="round" fill="none" opacity="` + pick2(glass, ".85", ".55") + `"/>`)
	o.WriteString(`</g>`)
	o.WriteString(shapeEl(s, pick2(glass, `fill="none" stroke="#e8f4ff" stroke-width="2.5" opacity=".8"`, `fill="none" stroke="#00000033" stroke-width="1.5"`)))
	if gold {
		for _, sp := range sparkles {
			x, y, k := sp[0], sp[1], sp[2]
			q := k / 4
			o.WriteString(`<path d="M` + itoa(x) + " " + itoa(y-k) + "L" + itoa(x+q) + " " + itoa(y-q) + "L" + itoa(x+k) + " " + itoa(y) + "L" + itoa(x+q) + " " + itoa(y+q) + "L" + itoa(x) + " " + itoa(y+k) + "L" + itoa(x-q) + " " + itoa(y+q) + "L" + itoa(x-k) + " " + itoa(y) + "L" + itoa(x-q) + " " + itoa(y-q) + `Z" fill="#fff8dc"/>`)
		}
	}
	drawCharms(&o, t, ornament.CharmsInOrder(in.Charms))
	if !in.Bare {
		o.WriteString(`<g transform="translate(120 280) scale(.65)" opacity=".8">` + ornament.StrokeText(occasionLabel(in.Occasion)+" 2026", 0, 0, 2, t.family.ink, "2", "") + `</g>`)
		if gold || glass {
			o.WriteString(`<rect x="186" y="9" width="52" height="18" rx="9" fill="#000" opacity=".55"/><g transform="translate(212 14) scale(.65)">` + ornament.StrokeText(pick2(gold, "GOLD", "GLASS"), 0, 0, 2, pick2(gold, "#e9c46a", "#cfe8ff"), "2.2", "") + `</g>`)
		}
	}
	o.WriteString(`</svg>`)
	return o.String()
}

func occasionLabel(occasion string) string {
	if occasion == "secret-santa" {
		return "SECRET SANTA"
	}
	return "BLIND HAT"
}

// Traits lists the ornament's metadata attributes.
func Traits(in ornament.Input) []ornament.Attribute {
	t := pick(in)
	return []ornament.Attribute{
		{Key: "Design", Value: ID},
		{Key: "Occasion", Value: occasionLabel(in.Occasion)},
		{Key: "Finish", Value: t.finish},
		{Key: "Theme", Value: t.family.name},
		{Key: "Palette", Value: itoa(t.palette + 1)},
		{Key: "Shape", Value: t.shape.name},
		{Key: "Pattern", Value: t.pattern},
		{Key: "Cap", Value: t.cap},
	}
}
