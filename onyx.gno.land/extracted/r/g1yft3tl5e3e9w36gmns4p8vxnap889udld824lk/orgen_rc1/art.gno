package orgen_rc1

import (
	"encoding/base64"
	"strconv"
	"strings"
)

// Art is inline SVG rendered as data: images, which gnoweb allows. Look:
// a night-blue card on a dot grid, an ember-to-violet border beam that
// slowly turns, and parchment text. Every image has alt text.

const (
	colBg      = "#0b1020"
	colPanel   = "#111833"
	colDot     = "#1e2a4a"
	colText    = "#f3e9d2"
	colMuted   = "#9aa4bf"
	colEmber   = "#ff8a3d"
	colGold    = "#f5c451"
	colViolet  = "#8b5cf6"
	colBlood   = "#ef4444"
	colGood    = "#22c55e"
	colEmpty   = "#26304d"
	fontFamily = "ui-sans-serif,system-ui,-apple-system,Segoe UI,Roboto,sans-serif"
)

// palettes colour each hero's cloak; rolled at birth.
var palettes = []struct{ Cloak, Trim string }{
	{"#7c3aed", "#c4b5fd"},
	{"#ea580c", "#fdba74"},
	{"#0891b2", "#67e8f9"},
	{"#16a34a", "#86efac"},
	{"#db2777", "#f9a8d4"},
	{"#ca8a04", "#fde047"},
}

type svgDoc struct {
	w, h int
	b    strings.Builder
}

func newSVG(w, h int) *svgDoc {
	s := &svgDoc{w: w, h: h}
	ws, hs := strconv.Itoa(w), strconv.Itoa(h)
	s.b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="` + ws + `" height="` + hs +
		`" viewBox="0 0 ` + ws + ` ` + hs + `" font-family="` + fontFamily + `">`)
	return s
}

func (s *svgDoc) add(parts ...string) {
	for _, p := range parts {
		s.b.WriteString(p)
	}
}

// image returns markdown for the SVG as a data: image.
func (s *svgDoc) image(alt string) string {
	s.b.WriteString("</svg>")
	enc := base64.StdEncoding.EncodeToString([]byte(s.b.String()))
	return "![" + mdAlt(alt) + "](data:image/svg+xml;base64," + enc + ")"
}

// frame draws the shared card: background, dot grid and turning border beam.
func (s *svgDoc) frame(id string) {
	w, h := strconv.Itoa(s.w), strconv.Itoa(s.h)
	cx, cy := strconv.Itoa(s.w/2), strconv.Itoa(s.h/2)
	s.add(`<defs>`,
		`<pattern id="`+id+`d" width="16" height="16" patternUnits="userSpaceOnUse"><circle cx="2" cy="2" r="1.2" fill="`+colDot+`"/></pattern>`,
		`<linearGradient id="`+id+`b" gradientUnits="userSpaceOnUse" x1="0" y1="0" x2="`+w+`" y2="`+h+`">`,
		`<stop offset="0" stop-color="`+colEmber+`"/><stop offset=".5" stop-color="`+colViolet+`"/><stop offset="1" stop-color="`+colGold+`"/>`,
		`<animateTransform attributeName="gradientTransform" type="rotate" from="0 `+cx+` `+cy+`" to="360 `+cx+` `+cy+`" dur="8s" repeatCount="indefinite"/>`,
		`</linearGradient>`,
		`<radialGradient id="`+id+`g"><stop offset="0" stop-color="`+colEmber+`" stop-opacity=".55"/><stop offset="1" stop-color="`+colEmber+`" stop-opacity="0"/></radialGradient>`,
		`</defs>`,
		`<rect x="1.5" y="1.5" width="`+strconv.Itoa(s.w-3)+`" height="`+strconv.Itoa(s.h-3)+`" rx="18" fill="`+colBg+`"/>`,
		`<rect x="1.5" y="1.5" width="`+strconv.Itoa(s.w-3)+`" height="`+strconv.Itoa(s.h-3)+`" rx="18" fill="url(#`+id+`d)"/>`,
		`<rect x="1.5" y="1.5" width="`+strconv.Itoa(s.w-3)+`" height="`+strconv.Itoa(s.h-3)+`" rx="18" fill="none" stroke="url(#`+id+`b)" stroke-width="3"/>`,
	)
}

func (s *svgDoc) text(x, y int, size int, fill, weight, str string) {
	s.add(`<text x="`, strconv.Itoa(x), `" y="`, strconv.Itoa(y), `" font-size="`, strconv.Itoa(size),
		`" fill="`, fill, `" font-weight="`, weight, `">`, xmlEsc(str), `</text>`)
}

func (s *svgDoc) centered(x, y int, size int, fill, weight, str string) {
	s.add(`<text x="`, strconv.Itoa(x), `" y="`, strconv.Itoa(y), `" font-size="`, strconv.Itoa(size),
		`" fill="`, fill, `" font-weight="`, weight, `" text-anchor="middle">`, xmlEsc(str), `</text>`)
}

// heroCard draws the portrait, HP pips, gold, depth gauge and items.
func heroCard(h *heroState) string {
	s := newSVG(640, 230)
	s.frame("h")
	pal := palettes[h.Look%len(palettes)]
	dead := h.HP <= 0

	// Portrait: a hooded figure holding a lantern, with an ember glow.
	s.add(`<circle cx="110" cy="118" r="88" fill="url(#hg)"/>`,
		`<circle cx="110" cy="118" r="72" fill="`, colPanel, `" stroke="`, pal.Trim, `" stroke-opacity=".35"/>`,
		`<path d="M70 190 Q74 120 110 98 Q146 120 150 190 Z" fill="`, pal.Cloak, `"/>`,
		`<path d="M86 100 Q90 58 110 52 Q130 58 134 100 Q122 90 110 90 Q98 90 86 100 Z" fill="`, pal.Cloak, `" stroke="`, pal.Trim, `" stroke-width="2"/>`,
		`<ellipse cx="110" cy="92" rx="17" ry="14" fill="#05070f"/>`,
		`<circle cx="104" cy="92" r="2.2" fill="`, colGold, `"/><circle cx="116" cy="92" r="2.2" fill="`, colGold, `"/>`,
		`<line x1="148" y1="140" x2="148" y2="158" stroke="`, colMuted, `" stroke-width="2"/>`,
		`<rect x="140" y="158" width="16" height="20" rx="4" fill="`, colGold, `" opacity=".95"/>`,
		`<circle cx="148" cy="168" r="14" fill="`, colGold, `" opacity=".25"><animate attributeName="opacity" values=".15;.4;.15" dur="2.4s" repeatCount="indefinite"/></circle>`,
	)
	if dead {
		s.add(`<rect x="38" y="46" width="144" height="144" rx="72" fill="#000" opacity=".55"/>`)
	}

	// Name and run line.
	s.text(228, 52, 24, colText, "700", h.Name)
	s.text(228, 76, 13, colMuted, "500", "Run "+strconv.Itoa(h.Run)+" · "+strconv.Itoa(h.Rounds)+" rounds survived · "+bandNames[bandOf(h.Depth)])

	// HP pips.
	s.text(228, 106, 12, colMuted, "600", "HP "+strconv.Itoa(h.HP)+"/"+strconv.Itoa(MaxHP))
	for i := 0; i < MaxHP; i++ {
		fill := colEmpty
		if i < h.HP {
			fill = colBlood
			if h.HP <= 5 {
				fill = colEmber
			}
		}
		s.add(`<rect x="`, strconv.Itoa(228+i*17), `" y="114" width="14" height="14" rx="3" fill="`, fill, `"/>`)
	}

	// Gold and depth.
	s.add(`<circle cx="236" cy="152" r="8" fill="`, colGold, `"/><circle cx="236" cy="152" r="4" fill="none" stroke="#a16207" stroke-width="1.5"/>`)
	s.text(250, 157, 14, colText, "600", strconv.Itoa(h.Gold)+" gold")
	s.add(`<path d="M352 144 l8 14 h-16 z" fill="`, colViolet, `"/>`)
	s.text(366, 157, 14, colText, "600", "Depth "+strconv.Itoa(h.Depth))

	// Depth gauge on the right edge: three bands, a marker for the hero.
	for b := 0; b < 3; b++ {
		col := []string{"#1d4ed8", "#6d28d9", "#7f1d1d"}[b]
		s.add(`<rect x="604" y="`, strconv.Itoa(28+b*58), `" width="12" height="56" rx="4" fill="`, col, `" opacity=".7"/>`)
	}
	my := 28 + clamp(h.Depth, 0, 11)*174/12
	s.add(`<path d="M596 `, strconv.Itoa(my), ` l-10 -6 v12 z" fill="`, colGold, `"/>`)

	// Items as chips.
	x := 228
	for _, it := range h.Items {
		name := items[it-1].Name
		w := 14 + len(name)*7
		if x+w > 590 {
			break
		}
		s.add(`<rect x="`, strconv.Itoa(x), `" y="176" width="`, strconv.Itoa(w), `" height="24" rx="12" fill="`, colPanel, `" stroke="`, kindColor(items[it-1].Kind), `"/>`)
		s.text(x+7, 192, 12, colText, "500", name)
		x += w + 6
	}
	if len(h.Items) == 0 {
		s.text(228, 192, 12, colMuted, "500", "Empty-handed")
	}

	alt := h.Name + ", HP " + strconv.Itoa(h.HP) + " of " + strconv.Itoa(MaxHP) + ", " + strconv.Itoa(h.Gold) +
		" gold, depth " + strconv.Itoa(h.Depth)
	return s.image(alt)
}

func kindColor(k Kind) string {
	switch k {
	case KindFight:
		return colBlood
	case KindSneak:
		return "#38bdf8"
	case KindWits:
		return colViolet
	}
	return colMuted
}

// diceStrip draws the dice faces of a resolved round and the sum against DC.
func diceStrip(e *Entry) string {
	if e.Notation == "" {
		return ""
	}
	n := len(e.Faces)
	w := 40 + n*64 + 300
	s := newSVG(w, 96)
	s.frame("d")
	edge := colGood
	if !e.Success {
		edge = colBlood
	}
	for i, f := range e.Faces {
		x := 24 + i*64
		s.add(`<rect x="`, strconv.Itoa(x), `" y="20" width="52" height="52" rx="10" fill="`, colText, `" stroke="`, edge, `" stroke-width="3"/>`)
		s.text(x+(26-6*len(strconv.Itoa(f))), 56, 26, colBg, "800", strconv.Itoa(f))
	}
	x := 32 + n*64
	line := "+" + strconv.Itoa(e.Bonus) + " items " + signed(e.Luck) + " omen = " + strconv.Itoa(e.Total)
	s.text(x, 44, 15, colText, "600", line)
	verdict := "≥ " + strconv.Itoa(e.DC) + " · SUCCESS"
	if !e.Success {
		verdict = "< " + strconv.Itoa(e.DC) + " · FAILURE"
	}
	s.text(x, 68, 15, edge, "800", verdict)
	alt := "Dice " + e.Notation + ": " + joinInts(e.Faces, ", ") + "; total " + strconv.Itoa(e.Total) +
		" against " + strconv.Itoa(e.DC)
	return s.image(alt)
}

// epitaphCard draws a tombstone for a fallen hero.
func epitaphCard(r *runState) string {
	s := newSVG(420, 300)
	s.frame("e")
	pal := palettes[r.Look%len(palettes)]
	s.add(`<path d="M110 270 V110 Q110 50 210 50 Q310 50 310 110 V270 Z" fill="#2a3150" stroke="`, pal.Trim, `" stroke-opacity=".6" stroke-width="2"/>`,
		`<rect x="70" y="262" width="280" height="14" rx="4" fill="#1b2238"/>`,
		`<circle cx="210" cy="60" r="40" fill="url(#eg)"/>`,
	)
	s.centered(210, 98, 15, colMuted, "700", "R.I.P.")
	center := func(y, size int, fill, weight, str string) {
		s.centered(210, y, size, fill, weight, str)
	}
	center(130, 16, colText, "800", r.Hero)
	center(156, 12, colMuted, "500", "Run "+strconv.Itoa(r.ID)+" · rounds "+strconv.Itoa(r.BornRound)+"–"+strconv.Itoa(r.DiedRound))
	center(184, 13, colGold, "700", "Depth "+strconv.Itoa(r.MaxDepth)+" · "+strconv.Itoa(r.Rounds)+" rounds")
	center(206, 13, colText, "600", strconv.Itoa(r.voters.Size())+" hands played")
	center(232, 12, colEmber, "600", "Undone by "+r.Cause)
	alt := "Tombstone of " + r.Hero + ": depth " + strconv.Itoa(r.MaxDepth) + ", " + strconv.Itoa(r.Rounds) +
		" rounds, undone by " + r.Cause
	return s.image(alt)
}

func xmlEsc(s string) string {
	r := strings.NewReplacer("&", "&amp;", "<", "&lt;", ">", "&gt;", `"`, "&quot;", "'", "&#39;")
	return r.Replace(s)
}

// mdAlt keeps alt text from breaking out of the image markdown.
func mdAlt(s string) string {
	r := strings.NewReplacer("[", "(", "]", ")", "\n", " ")
	return r.Replace(s)
}

func signed(n int) string {
	if n >= 0 {
		return "+" + strconv.Itoa(n)
	}
	return strconv.Itoa(n)
}

func joinInts(xs []int, sep string) string {
	parts := make([]string, len(xs))
	for i, x := range xs {
		parts[i] = strconv.Itoa(x)
	}
	return strings.Join(parts, sep)
}
