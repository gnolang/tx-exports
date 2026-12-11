package orgen

import (
	"encoding/base64"
	"strconv"
	"strings"
)

// Art: the Lantern House's own hand-kept board. Warm parchment cards with
// hand-inked borders (a seeded wobble, drawn twice like a pen going over a
// line), votes chalked as tally marks on a slate, pip dice, and an ink stamp
// for every verdict. Earthy dye colours, a serif for names, no glow and no
// neon. Everything is inline SVG served as data: images, with alt text.

const (
	colPaper    = "#F4ECDD"
	colPaperDim = "#E9DDC7"
	colInk      = "#2A2420"
	colInkSoft  = "#6E6259"
	colMadder   = "#9E3B2C" // wounds, failure
	colBrass    = "#A9822B" // gold
	colMoss     = "#3F6B48" // success
	colWoad     = "#2F4F6B"
	colPlum     = "#5E3F66"
	colSlate    = "#2F3B36" // chalkboard
	colChalk    = "#EDEAE0"
	fontSerif   = "Iowan Old Style,Palatino Linotype,Palatino,Book Antiqua,Georgia,serif"
	fontSans    = "ui-sans-serif,system-ui,-apple-system,Segoe UI,Roboto,sans-serif"
)

// palettes are cloak dyes, rolled at birth: madder, woad, weld, moss, plum, umber.
var palettes = []struct{ Cloak, Trim string }{
	{"#9E3B2C", "#C7705E"},
	{"#2F4F6B", "#5E7F9E"},
	{"#A9822B", "#D1AE5A"},
	{"#3F6B48", "#6E9672"},
	{"#5E3F66", "#8C6B93"},
	{"#6B4A2E", "#9A7653"},
}

type svgDoc struct {
	w, h int
	seed uint32
	b    strings.Builder
}

// newSVG starts a drawing. key seeds the ink wobble, so the same card is
// drawn the same way every time it is rendered.
func newSVG(w, h int, key string) *svgDoc {
	s := &svgDoc{w: w, h: h, seed: 2166136261}
	for i := 0; i < len(key); i++ {
		s.seed = (s.seed ^ uint32(key[i])) * 16777619
	}
	ws, hs := strconv.Itoa(w), strconv.Itoa(h)
	s.b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="` + ws + `" height="` + hs +
		`" viewBox="0 0 ` + ws + ` ` + hs + `" font-family="` + fontSerif + `">`)
	return s
}

func (s *svgDoc) add(parts ...string) {
	for _, p := range parts {
		s.b.WriteString(p)
	}
}

// image closes the drawing and returns it as a markdown data: image.
func (s *svgDoc) image(alt string) string {
	s.b.WriteString("</svg>")
	enc := base64.StdEncoding.EncodeToString([]byte(s.b.String()))
	return "![" + mdAlt(alt) + "](data:image/svg+xml;base64," + enc + ")"
}

// jit returns a deterministic jitter in tenths of a pixel, in [-max, max].
func (s *svgDoc) jit(max int) int {
	s.seed = s.seed*1664525 + 1013904223
	return int(s.seed>>16)%(2*max+1) - max
}

// px formats tenths of a pixel as a decimal string.
func px(tenths int) string {
	sign := ""
	if tenths < 0 {
		sign = "-"
		tenths = -tenths
	}
	return sign + strconv.Itoa(tenths/10) + "." + strconv.Itoa(tenths%10)
}

// inkLine draws a hand-inked line: a slightly bowed curve, gone over twice.
func (s *svgDoc) inkLine(x1, y1, x2, y2 int, color string, width string) {
	for pass := 0; pass < 2; pass++ {
		ax, ay := x1*10+s.jit(12), y1*10+s.jit(12)
		bx, by := x2*10+s.jit(12), y2*10+s.jit(12)
		cx, cy := (ax+bx)/2+s.jit(18), (ay+by)/2+s.jit(18)
		op := "1"
		if pass == 1 {
			op = ".55"
		}
		s.add(`<path d="M`, px(ax), ` `, px(ay), ` Q`, px(cx), ` `, px(cy), ` `, px(bx), ` `, px(by),
			`" fill="none" stroke="`, color, `" stroke-width="`, width, `" stroke-linecap="round" opacity="`, op, `"/>`)
	}
}

func (s *svgDoc) inkRect(x, y, w, h int, color, width string) {
	s.inkLine(x, y, x+w, y, color, width)
	s.inkLine(x+w, y, x+w, y+h, color, width)
	s.inkLine(x+w, y+h, x, y+h, color, width)
	s.inkLine(x, y+h, x, y, color, width)
}

// card draws the parchment, a hand-inked frame with an inner rule, and
// small diamonds at the corners, like a printed tabletop card.
func (s *svgDoc) card() {
	w, h := s.w, s.h
	s.add(`<rect x="3" y="3" width="`, strconv.Itoa(w-6), `" height="`, strconv.Itoa(h-6), `" rx="6" fill="`, colPaper, `"/>`)
	s.inkRect(6, 6, w-12, h-12, colInk, "1.6")
	s.add(`<rect x="12" y="12" width="`, strconv.Itoa(w-24), `" height="`, strconv.Itoa(h-24),
		`" fill="none" stroke="`, colInkSoft, `" stroke-width=".6" opacity=".6"/>`)
	for _, c := range [][2]int{{12, 12}, {w - 12, 12}, {12, h - 12}, {w - 12, h - 12}} {
		s.add(`<path d="M`, strconv.Itoa(c[0]), ` `, strconv.Itoa(c[1]-4), ` l4 4 l-4 4 l-4 -4 z" fill="`, colMadder, `"/>`)
	}
}

func (s *svgDoc) text(x, y, size int, fill, weight, str string) {
	s.add(`<text x="`, strconv.Itoa(x), `" y="`, strconv.Itoa(y), `" font-size="`, strconv.Itoa(size),
		`" fill="`, fill, `" font-weight="`, weight, `">`, xmlEsc(str), `</text>`)
}

func (s *svgDoc) centered(x, y, size int, fill, weight, str string) {
	s.add(`<text x="`, strconv.Itoa(x), `" y="`, strconv.Itoa(y), `" font-size="`, strconv.Itoa(size),
		`" fill="`, fill, `" font-weight="`, weight, `" text-anchor="middle">`, xmlEsc(str), `</text>`)
}

// label is small spaced capitals in the sans face, for meta lines.
func (s *svgDoc) label(x, y int, fill, str string) {
	s.add(`<text x="`, strconv.Itoa(x), `" y="`, strconv.Itoa(y), `" font-size="10.5" letter-spacing="1.6" font-family="`,
		fontSans, `" fill="`, fill, `" font-weight="600">`, xmlEsc(strings.ToUpper(str)), `</text>`)
}

// lanternMark draws the Orgen mark: the Lantern House's brass lantern, lit,
// with a warm halo and a few inked rays. It is drawn on a 100x100 grid and
// scaled to fit a box of 2r around (cx, cy).
func (s *svgDoc) lanternMark(cx, cy, r int) {
	k := r * 2 // scale in hundredths
	scale := strconv.Itoa(k/100) + "." + strconv.Itoa(k%100/10) + strconv.Itoa(k%10)
	s.add(`<g transform="translate(`, strconv.Itoa(cx-r), ` `, strconv.Itoa(cy-r), `) scale(`, scale, `)" stroke-linejoin="round" stroke-linecap="round">`,
		// Halo.
		`<circle cx="50" cy="54" r="44" fill="#F2D48A" opacity=".28"/>`,
		`<circle cx="50" cy="54" r="30" fill="#F2D48A" opacity=".35"/>`)
	// Rays, inked by hand: three on each side.
	for _, deg := range []int{155, 185, 215, 325, 355, 25} {
		x1, y1 := polar(50, 54, 36, deg)
		x2, y2 := polar(50, 54, 46, deg)
		s.add(`<line x1="`, strconv.Itoa(x1), `" y1="`, strconv.Itoa(y1), `" x2="`, strconv.Itoa(x2), `" y2="`, strconv.Itoa(y2),
			`" stroke="`, colBrass, `" stroke-width="3"/>`)
	}
	s.add(
		// Ring and cap.
		`<circle cx="50" cy="10" r="5" fill="none" stroke="`, colInk, `" stroke-width="3"/>`,
		`<path d="M35 27 L50 15 L65 27 Z" fill="`, colBrass, `" stroke="`, colInk, `" stroke-width="2.6"/>`,
		`<rect x="31" y="26" width="38" height="6" rx="2" fill="`, colBrass, `" stroke="`, colInk, `" stroke-width="2.6"/>`,
		// Glass, frame and flame.
		`<rect x="35" y="32" width="30" height="40" rx="3" fill="#FBEBC0" stroke="`, colInk, `" stroke-width="2.6"/>`,
		`<path d="M50 41 C57 50 58 57 50 65 C42 57 43 50 50 41 Z" fill="#E08A2B" stroke="`, colMadder, `" stroke-width="1.6"/>`,
		`<path d="M50 52 C53 56 53 59 50 62 C47 59 47 56 50 52 Z" fill="#F7D36B"/>`,
		`<line x1="43" y1="32" x2="43" y2="72" stroke="`, colInk, `" stroke-width="1.4"/>`,
		`<line x1="57" y1="32" x2="57" y2="72" stroke="`, colInk, `" stroke-width="1.4"/>`,
		// Base and foot.
		`<rect x="31" y="72" width="38" height="7" rx="2" fill="`, colBrass, `" stroke="`, colInk, `" stroke-width="2.6"/>`,
		`<rect x="37" y="79" width="26" height="5" rx="1" fill="`, colInk, `"/>`,
		`</g>`)
}

// sin and cos of whole degrees, scaled by 1000, for the few angles we use.
func polar(cx, cy, r, deg int) (int, int) {
	return cx + r*cos1000(deg)/1000, cy + r*sin1000(deg)/1000
}

func sin1000(deg int) int { return cos1000(90 - deg) }

func cos1000(deg int) int {
	deg = ((deg % 360) + 360) % 360
	sign := 1
	if deg > 180 {
		deg = 360 - deg
	}
	if deg > 90 {
		deg = 180 - deg
		sign = -1
	}
	// cos table in steps of 5 degrees, 0..90.
	table := []int{1000, 996, 985, 966, 940, 906, 866, 819, 766, 707, 643, 574, 500, 423, 342, 259, 174, 87, 0}
	i, f := deg/5, deg%5
	v := table[i]
	if f > 0 && i < len(table)-1 {
		v += (table[i+1] - table[i]) * f / 5
	}
	return sign * v
}

func max1(n int) int {
	if n < 1 {
		return 1
	}
	return n
}

// ── Banner ───────────────────────────────────────────────────────────────

// banner is the realm's masthead: the lantern, the wordmark and the promise.
func banner() string {
	s := newSVG(720, 118, "orgen-banner")
	s.card()
	s.lanternMark(70, 61, 40)
	s.add(`<text x="122" y="66" font-size="40" letter-spacing="9" fill="`, colInk, `" font-weight="700">ORGEN</text>`)
	s.inkLine(124, 78, 330, 78, colMadder, "1.4")
	s.add(`<text x="124" y="97" font-size="15" font-style="italic" fill="`, colInkSoft, `">One hero, played by everyone on Gno.land.</text>`)
	s.label(560, 50, colInkSoft, "the lantern house")
	s.label(560, 68, colInkSoft, "played on-chain")
	s.label(560, 86, colMadder, "one vote per hand")
	return s.image("Orgen: one hero, played by everyone on Gno.land")
}

// ── Hero card ────────────────────────────────────────────────────────────

func heroCard(h *heroState) string {
	s := newSVG(720, 250, "hero:"+h.Name)
	s.card()
	pal := palettes[h.Look%len(palettes)]
	dead := h.HP <= 0

	// A doorway arch behind the hero, then the cloaked figure in ink.
	s.add(`<path d="M52 222 V104 Q52 44 122 44 Q192 44 192 104 V222 Z" fill="`, colPaperDim, `"/>`)
	s.inkLine(52, 222, 52, 104, colInkSoft, "1.2")
	s.inkLine(192, 222, 192, 104, colInkSoft, "1.2")
	s.add(`<path d="M52 104 Q52 44 122 44 Q192 44 192 104" fill="none" stroke="`, colInkSoft, `" stroke-width="1.2"/>`)
	s.add(`<path d="M80 222 Q84 140 122 116 Q160 140 164 222 Z" fill="`, pal.Cloak, `" stroke="`, colInk, `" stroke-width="2" stroke-linejoin="round"/>`,
		`<path d="M96 120 Q98 72 122 64 Q146 72 148 120 Q136 108 122 108 Q108 108 96 120 Z" fill="`, pal.Cloak, `" stroke="`, colInk, `" stroke-width="2" stroke-linejoin="round"/>`,
		`<path d="M122 66 Q128 92 122 116" fill="none" stroke="`, pal.Trim, `" stroke-width="1.4"/>`,
		`<ellipse cx="122" cy="104" rx="16" ry="12" fill="`, colInk, `"/>`,
		`<circle cx="116" cy="104" r="2" fill="`, colPaper, `"/><circle cx="128" cy="104" r="2" fill="`, colPaper, `"/>`,
		// Hatching on the cloak, woodcut style.
		`<path d="M96 170 l10 -10 M100 186 l14 -14 M104 202 l18 -18 M140 202 l10 -10" stroke="`, colInk, `" stroke-width="1" opacity=".35"/>`,
		// The lantern: brass frame and a small flame that breathes.
		`<line x1="168" y1="150" x2="168" y2="166" stroke="`, colInk, `" stroke-width="1.6"/>`,
		`<rect x="160" y="166" width="16" height="22" rx="3" fill="`, colPaper, `" stroke="`, colInk, `" stroke-width="1.6"/>`,
		`<path d="M168 171 q4 6 0 12 q-4 -6 0 -12 z" fill="#D9822B"><animate attributeName="opacity" values="1;.6;1" dur="2.6s" repeatCount="indefinite"/></path>`,
	)
	if dead {
		s.add(`<path d="M52 222 V104 Q52 44 122 44 Q192 44 192 104 V222 Z" fill="`, colInk, `" opacity=".45"/>`)
	}

	// Name and meta line.
	s.text(222, 66, 28, colInk, "700", h.Name)
	s.label(224, 88, colInkSoft, "Run "+strconv.Itoa(h.Run)+"  ·  "+plural(h.Rounds, "round", "rounds")+" survived  ·  the "+bandNames[bandOf(h.Depth)])

	// Hit points as inked hearts.
	s.label(224, 118, colInkSoft, "Hit points "+strconv.Itoa(h.HP)+" / "+strconv.Itoa(MaxHP))
	for i := 0; i < MaxHP; i++ {
		x, y := 224+i*20, 126
		fill := "none"
		if i < h.HP {
			fill = colMadder
		}
		s.add(`<path transform="translate(`, strconv.Itoa(x), ` `, strconv.Itoa(y),
			`)" d="M8 14 L1.6 7.6 A3.6 3.6 0 0 1 8 3.4 A3.6 3.6 0 0 1 14.4 7.6 Z" fill="`, fill,
			`" stroke="`, colInk, `" stroke-width="1.1" stroke-linejoin="round"/>`)
	}

	// Gold and depth.
	s.add(`<circle cx="232" cy="168" r="8" fill="`, colBrass, `" stroke="`, colInk, `" stroke-width="1.2"/>`,
		`<circle cx="232" cy="168" r="4" fill="none" stroke="`, colPaper, `" stroke-width="1"/>`)
	s.text(246, 173, 15, colInk, "600", strconv.Itoa(h.Gold)+" gold")
	s.add(`<path d="M352 176 h6 v-5 h6 v-5 h6 v-5 h6" fill="none" stroke="`, colInk, `" stroke-width="1.6"/>`)
	s.text(386, 173, 15, colInk, "600", "Depth "+strconv.Itoa(h.Depth))

	// Items as luggage tags, with a dot in the colour of their kind.
	x := 224
	for _, it := range h.Items {
		name := items[it-1].Name
		w := 26 + len(name)*7
		if x+w > 640 {
			break
		}
		s.inkRect(x, 192, w, 24, colInk, "1")
		s.add(`<circle cx="`, strconv.Itoa(x+10), `" cy="204" r="3.5" fill="`, kindColor(items[it-1].Kind), `"/>`)
		s.text(x+18, 208, 12, colInk, "500", name)
		x += w + 8
	}
	if len(h.Items) == 0 {
		s.add(`<text x="224" y="208" font-size="13" font-style="italic" fill="`, colInkSoft, `">Empty-handed, for now.</text>`)
	} else {
		// A key for the dots: what each item adds.
		s.add(`<text x="224" y="232" font-size="10" font-family="`, fontSans, `" fill="`, colInkSoft, `">+1 to rolls of its kind:</text>`)
		lx := 340
		for _, k := range []Kind{KindFight, KindSneak, KindWits} {
			s.add(`<circle cx="`, strconv.Itoa(lx), `" cy="229" r="3.5" fill="`, kindColor(k), `"/>`)
			s.add(`<text x="`, strconv.Itoa(lx+7), `" y="232" font-size="10" font-family="`, fontSans, `" fill="`, colInkSoft, `">`, k.String(), `</text>`)
			lx += 52
		}
	}

	// The depth rope on the right: three bands, a knot for the hero.
	s.inkLine(672, 34, 672, 216, colInk, "1.4")
	for b := 0; b < 3; b++ {
		y := 34 + b*61
		s.inkLine(664, y, 680, y, colInk, "1.2")
		// Each band's name runs up the rope's left side, centred in its band.
		s.add(`<text x="660" y="`, strconv.Itoa(y+30), `" font-size="9" font-family="`, fontSans, `" fill="`, colInkSoft,
			`" text-anchor="middle" transform="rotate(-90 660 `, strconv.Itoa(y+30), `)" letter-spacing="1">`, strings.ToUpper(bandNames[b]), `</text>`)
	}
	ky := 34 + clamp(h.Depth, 0, 11)*182/12
	s.add(`<circle cx="672" cy="`, strconv.Itoa(ky), `" r="6" fill="`, colMadder, `" stroke="`, colInk, `" stroke-width="1.2"/>`)

	alt := h.Name + ": " + strconv.Itoa(h.HP) + " of " + strconv.Itoa(MaxHP) + " hit points, " + strconv.Itoa(h.Gold) +
		" gold, depth " + strconv.Itoa(h.Depth)
	return s.image(alt)
}

func kindColor(k Kind) string {
	switch k {
	case KindFight:
		return colMadder
	case KindSneak:
		return colWoad
	case KindWits:
		return colPlum
	}
	return colInkSoft
}

// ── Tally board ──────────────────────────────────────────────────────────

// tallyBoard chalks tonight's votes on the house slate.
func tallyBoard(enc *Encounter, counts []int, roundNo int) string {
	rows := len(enc.Choices)
	h := 64 + rows*40
	s := newSVG(720, h, "tally:"+strconv.Itoa(roundNo))
	s.add(`<rect x="3" y="3" width="714" height="`, strconv.Itoa(h-6), `" rx="8" fill="#6B4A2E"/>`,
		`<rect x="13" y="13" width="694" height="`, strconv.Itoa(h-26), `" rx="4" fill="`, colSlate, `"/>`)
	s.add(`<text x="34" y="44" font-size="15" font-style="italic" fill="`, colChalk, `" opacity=".85">Round `, strconv.Itoa(roundNo), ` · the hands so far</text>`)
	for i, c := range enc.Choices {
		y := 76 + i*40
		s.add(`<text x="34" y="`, strconv.Itoa(y), `" font-size="17" fill="`, colChalk, `">`, strconv.Itoa(i), `  `, xmlEsc(c.Label), `</text>`)
		n := counts[i]
		shown := n
		if shown > 25 {
			shown = 25
		}
		x := 330
		for g := 0; g < shown; g += 5 {
			in := shown - g
			if in > 5 {
				in = 5
			}
			for k := 0; k < in && k < 4; k++ {
				s.inkLine(x+k*7, y-17, x+k*7, y+3, colChalk, "2")
			}
			if in == 5 {
				s.inkLine(x-4, y-1, x+26, y-14, colChalk, "2")
			}
			x += 44
		}
		if n > 25 {
			s.text(x, y, 15, colChalk, "600", "+"+strconv.Itoa(n-25))
			x += 36
		}
		if n == 0 {
			s.add(`<text x="330" y="`, strconv.Itoa(y), `" font-size="14" font-style="italic" fill="`, colChalk, `" opacity=".5">no hands yet</text>`)
		} else {
			s.text(660, y, 17, colChalk, "700", strconv.Itoa(n))
		}
	}
	parts := make([]string, len(enc.Choices))
	for i, c := range enc.Choices {
		parts[i] = c.Label + " " + strconv.Itoa(counts[i])
	}
	return s.image("Votes so far: " + strings.Join(parts, ", "))
}

// ── Dice ─────────────────────────────────────────────────────────────────

var pipLayout = [][][2]int{
	{},
	{{0, 0}},
	{{-1, -1}, {1, 1}},
	{{-1, -1}, {0, 0}, {1, 1}},
	{{-1, -1}, {1, -1}, {-1, 1}, {1, 1}},
	{{-1, -1}, {1, -1}, {0, 0}, {-1, 1}, {1, 1}},
	{{-1, -1}, {1, -1}, {-1, 0}, {1, 0}, {-1, 1}, {1, 1}},
}

// diceStrip draws the faces of a roll, the sum against the difficulty, and
// an ink stamp with the verdict.
func diceStrip(e *Entry) string {
	if e.Notation == "" {
		return ""
	}
	s := newSVG(720, 120, "dice:"+e.Seed)
	s.card()
	for i, f := range e.Faces {
		x := 34 + i*76
		s.add(`<rect x="`, strconv.Itoa(x), `" y="28" width="60" height="60" rx="10" fill="#FFFDF7"/>`)
		s.inkRect(x, 28, 60, 60, colInk, "1.6")
		if f >= 1 && f <= 6 {
			for _, p := range pipLayout[f] {
				s.add(`<circle cx="`, strconv.Itoa(x+30+p[0]*16), `" cy="`, strconv.Itoa(58+p[1]*16), `" r="5" fill="`, colInk, `"/>`)
			}
		} else {
			s.centered(x+30, 68, 26, colInk, "700", strconv.Itoa(f))
		}
	}
	x := 50 + len(e.Faces)*76
	s.label(x, 46, colInkSoft, "dice "+strconv.Itoa(e.Total-e.Bonus-e.Luck)+"  ·  items "+signed(e.Bonus)+"  ·  omen "+signed(e.Luck))
	s.text(x, 80, 30, colInk, "700", strconv.Itoa(e.Total))
	s.text(x+12+len(strconv.Itoa(e.Total))*17, 80, 17, colInkSoft, "500", "against "+strconv.Itoa(e.DC))

	// The verdict, stamped in ink.
	col, word := colMoss, "SUCCESS"
	if !e.Success {
		col, word = colMadder, "FAILURE"
	}
	s.add(`<g transform="rotate(-8 610 60)">`,
		`<rect x="548" y="38" width="124" height="44" rx="6" fill="none" stroke="`, col, `" stroke-width="3"/>`,
		`<rect x="553" y="43" width="114" height="34" rx="4" fill="none" stroke="`, col, `" stroke-width="1"/>`,
		`<text x="610" y="67" font-size="18" letter-spacing="3" text-anchor="middle" font-family="`, fontSans, `" font-weight="800" fill="`, col, `">`, word, `</text></g>`)
	alt := "Dice " + e.Notation + " showed " + joinInts(e.Faces, " and ") + ", total " + strconv.Itoa(e.Total) +
		" against " + strconv.Itoa(e.DC) + ": " + strings.ToLower(word)
	return s.image(alt)
}

// ── Tombstone ────────────────────────────────────────────────────────────

func epitaphCard(r *runState) string {
	s := newSVG(440, 320, "stone:"+strconv.Itoa(r.ID))
	s.card()
	pal := palettes[r.Look%len(palettes)]
	s.add(`<path d="M120 286 V128 Q120 58 220 58 Q320 58 320 128 V286 Z" fill="#DCD2C0"/>`)
	s.inkLine(120, 286, 120, 128, colInk, "1.8")
	s.inkLine(320, 286, 320, 128, colInk, "1.8")
	s.add(`<path d="M120 128 Q120 58 220 58 Q320 58 320 128" fill="none" stroke="`, colInk, `" stroke-width="1.8"/>`)
	s.inkLine(84, 288, 356, 288, colInk, "1.6")
	// Grass at the foot, and a sprig in the hero's colours.
	s.add(`<path d="M100 288 l4 -10 l3 10 M140 288 l3 -8 l3 8 M296 288 l4 -11 l3 11 M334 288 l3 -8 l3 8" fill="none" stroke="`, colMoss, `" stroke-width="1.4"/>`,
		`<path d="M214 288 q-6 -20 6 -34 M220 254 q10 4 12 -6" fill="none" stroke="`, pal.Cloak, `" stroke-width="1.6"/>`,
		`<circle cx="232" cy="247" r="4" fill="`, pal.Trim, `"/>`)
	s.centered(220, 104, 13, colInkSoft, "700", "HERE LIES")
	nameSize := 19
	if len(r.Hero) > 18 {
		nameSize = 16
	}
	s.centered(220, 134, nameSize, colInk, "700", r.Hero)
	s.inkLine(170, 146, 270, 146, colMadder, "1.2")
	s.centered(220, 170, 13, colInk, "500", "Depth "+strconv.Itoa(r.MaxDepth)+"  ·  "+plural(r.Rounds, "round", "rounds"))
	s.centered(220, 192, 13, colInk, "500", "Carried by "+plural(r.voters.Size(), "hand", "hands"))
	s.add(`<text x="220" y="220" font-size="13" font-style="italic" text-anchor="middle" fill="`, colMadder, `">undone by `, xmlEsc(r.Cause), `</text>`)
	s.lanternMark(372, 70, 28)
	alt := "Tombstone of " + r.Hero + ": depth " + strconv.Itoa(r.MaxDepth) + ", " + strconv.Itoa(r.Rounds) +
		" rounds, carried by " + plural(r.voters.Size(), "hand", "hands") + ", undone by " + r.Cause
	return s.image(alt)
}

// ── Helpers ──────────────────────────────────────────────────────────────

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
