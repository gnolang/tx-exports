package crowdpad

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"

	chip8 "gno.land/p/nym-crowdpad001/dev1/chip8/v0"
)

// The home page opens on the hero: one machine's committed frame, drawn large
// as an amber monitor, with the line "Validators computed this. There is no
// server." under it. Everything in the picture comes from state: the pixels
// are the framebuffer with the afterglow diff of the last tx (Prev XOR FB),
// and the two readouts on the bezel (the last tx's height and the first 8 hex
// digits of the frame hash) are drawn with the CHIP-8 font sprites stored in
// that machine's own memory at 0x050. Static SVG: no animation, no script, no
// external resource, so a screenshot of the page is an honest frame.

// heroBox is the machine the hero shows: the exhibit if it is set and its ROM
// is reviewed and not hidden, else the shared arcade if its ROM is not hidden,
// else nil (no hero; the page starts with the ROM list).
func heroBox() (*Box, bool) {
	if exhibit != "" {
		if v := machines.Get(key(exhibit)); v != nil {
			bx := v.(*Box)
			if r := romOf(bx); r != nil && r.Reviewed && !r.Hidden {
				return bx, true
			}
		}
	}
	if shared != "" {
		if v := machines.Get(key(shared)); v != nil {
			bx := v.(*Box)
			if r := romOf(bx); r != nil && !r.Hidden {
				return bx, false
			}
		}
	}
	return nil, false
}

// monitorSVG draws machine m (last tx at height h) as a monitor (the hero, the
// machine page and the shared arcade use it): brass-edged
// bezel, the 64x32 screen with the afterglow diff, a soft phosphor glow,
// scanlines and a vignette; on the bezel, the height (left, beside the power
// lamp) and the frame hash prefix (right) in the machine's own font.
// Units are CHIP-8 pixels; the screen sits at (3,3).
func monitorSVG(m *chip8.Machine, prev [chip8.Height]uint64, h int64) string {
	var both, drawn, erased [chip8.Height]uint64
	for r := 0; r < chip8.Height; r++ {
		both[r] = m.FB[r] & prev[r]
		drawn[r] = m.FB[r] &^ prev[r]
		erased[r] = prev[r] &^ m.FB[r]
	}
	pb, pd := chip8.PathData(both), chip8.PathData(drawn)
	var b strings.Builder
	b.WriteString("<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 70 42' width='770' height='462'>")
	b.WriteString("<defs><filter id='g' x='-20%' y='-40%' width='140%' height='180%'><feGaussianBlur stdDeviation='.8'/></filter><filter id='l' x='-200%' y='-200%' width='500%' height='500%'><feGaussianBlur stdDeviation='.5'/></filter>")
	b.WriteString("<pattern id='s' width='64' height='1' patternUnits='userSpaceOnUse'><rect y='.82' width='64' height='.18' fill='#000' fill-opacity='.1'/></pattern>")
	b.WriteString("<radialGradient id='v' r='.75'><stop offset='.55' stop-opacity='0'/><stop offset='1' stop-opacity='.5'/></radialGradient>")
	b.WriteString("<path id='p' d='" + pb + "'/><path id='d' d='" + pd + "'/></defs>")
	// bezel and screen recess
	b.WriteString("<rect x='.3' y='.3' width='69.4' height='41.4' rx='2.2' fill='" + colorBezel + "' stroke='" + colorBrass + "' stroke-width='.3'/>")
	b.WriteString("<rect x='2.3' y='2.3' width='65.4' height='33.4' rx='1' fill='#0A0806'/>")
	b.WriteString("<g transform='translate(3 3)'><rect width='64' height='32' fill='" + chip8.ColorBackground + "'/>")
	if pb != "" || pd != "" {
		b.WriteString("<g filter='url(#g)' opacity='.85'><use href='#p' fill='" + chip8.ColorPersisted + "'/><use href='#d' fill='" + chip8.ColorDrawn + "'/></g>")
	}
	if d := chip8.OutlineData(erased); d != "" {
		b.WriteString("<path fill='none' stroke='" + chip8.ColorErased + "' stroke-width='.24' d='" + d + "'/>")
	}
	b.WriteString("<g shape-rendering='crispEdges'><use href='#p' fill='" + chip8.ColorPersisted + "'/><use href='#d' fill='" + chip8.ColorDrawn + "'/></g>")
	b.WriteString("<rect width='64' height='32' fill='url(#s)'/><rect width='64' height='32' fill='url(#v)'/></g>")
	// bezel readouts: power lamp + tx height (left), frame hash prefix (right)
	b.WriteString("<circle cx='4.4' cy='38.7' r='.7' fill='" + chip8.ColorPersisted + "' filter='url(#l)'/><circle cx='4.4' cy='38.7' r='.55' fill='" + chip8.ColorPersisted + "'/>")
	hs := strconv.FormatInt(h, 10)
	b.WriteString("<g transform='translate(6.4 37) scale(.7)' fill='" + colorInkDim + "' shape-rendering='crispEdges'><path d='" + fontPath(m, hs) + "'/></g>")
	fh := strings.ToUpper(m.FrameHash()[:8])
	x := 67 - float64(len(fh)*5-1)*0.7 // right-aligned to the screen's right edge
	b.WriteString("<g transform='translate(" + strconv.FormatFloat(x, 'f', 1, 64) + " 37) scale(.7)' fill='" + colorBrass + "' shape-rendering='crispEdges'><path d='" + fontPath(m, fh) + "'/></g>")
	b.WriteString("</svg>")
	return b.String()
}

// Bezel colours (design.md "Lantern phosphor"): --bezel, --brass, --ink-dim.
const (
	colorBezel  = "#2A2219"
	colorBrass  = "#B08D57"
	colorInkDim = "#9C8F7A"
)

// fontPath is SVG path data for the hex digits of s (0-9, A-F; anything else
// is skipped as a blank cell) drawn with the 4x5 font sprites in m's memory at
// FontAddr, one glyph every 5 units. A ROM that overwrote its font shows
// what is in its memory: that is the point.
func fontPath(m *chip8.Machine, s string) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		d := strings.IndexByte(hexChars, s[i])
		if d < 0 {
			continue
		}
		for row := 0; row < 5; row++ {
			bits := m.Mem[(chip8.FontAddr+d*5+row)%chip8.MemSize] >> 4
			for col := 0; col < 4; {
				if bits&(0x8>>uint(col)) == 0 {
					col++
					continue
				}
				run := 0
				for col+run < 4 && bits&(0x8>>uint(col+run)) != 0 {
					run++
				}
				n := strconv.Itoa(run)
				b.WriteString("M" + strconv.Itoa(i*5+col) + " " + strconv.Itoa(row) + "h" + n + "v1h-" + n + "z")
				col += run
			}
		}
	}
	return b.String()
}

// computedBy is the hero's claim. On the local dev chain (gnodev, one node)
// it does not say "validators". gnoweb is a server, so the claim is about ours:
// no server of ours, no off-chain emulator.
func computedBy() string {
	if runtime.ChainID() == "dev" {
		return "**A gnodev chain computed this. No server of ours, no off-chain emulator.**"
	}
	return "**Validators computed this. No server of ours, no off-chain emulator.**"
}

// webBase is the gnoweb origin of this chain, for share lines ("" on any other
// chain id, e.g. after a testnet reset: the line then carries the
// path only, never a localhost link).
func webBase() string {
	switch runtime.ChainID() {
	case "gnoland-1":
		return "https://gno.land"
	case "onyx-1":
		return "https://onyx.testnets.gno.land"
	case "dev":
		return "http://127.0.0.1:8888"
	}
	return ""
}

// shareLine is a copy-paste line for machine bx: its position, or its finish
// and score when it halted with V0 = 1, plus the link to fork it. A quote, so
// it wraps at any width and a triple-click selects all of it.
func shareLine(bx *Box, m *chip8.Machine) string {
	r := romOf(bx)
	name := "a CHIP-8 ROM"
	if r != nil {
		name = sanitize.InlineText(r.Name)
	}
	url := webBase() + link("m/"+bx.ID)
	fh := m.FrameHash()[:12]
	if m.State == chip8.Halted && m.V[0] == 1 {
		return "> I finished " + name + " on Crowdpad: score " + strconv.Itoa(int(m.V[1])) + " in " + plural(bx.Moves, "move") +
			" (machine " + bx.ID + ", frame " + fh + "). Every frame was computed on-chain. Fork it and beat me: " + url + "\n\n"
	}
	return "> Crowdpad: " + name + ", machine " + bx.ID + " at " + plural(bx.Moves, "move") + " (frame " + fh +
		"). Every frame was computed on-chain. Fork this position and keep playing: " + url + "\n\n"
}

// writeHero is the first viewport of the home page. The gnokey fee warning
// goes right under its Fork button, the first button on the page.
func writeHero(b *strings.Builder, warned *bool) {
	bx, isExhibit := heroBox()
	if bx == nil {
		b.WriteString(computedBy() + " Every keypress is a transaction: the chain runs the CHIP-8 cycles and this page draws the screen from state.\n\n")
		return
	}
	m := bx.machine()
	r := romOf(bx)
	what := "the exhibit"
	if !isExhibit {
		what = "the shared arcade"
	}
	b.WriteString("![" + what + ", machine " + bx.ID + ": " + sanitize.InlineText(r.Name) + ", frame " + m.FrameHash()[:12] +
		"](data:image/svg+xml;base64," + b64(monitorSVG(m, bx.prevFB(), bx.LastTx)) + ")\n\n")
	b.WriteString(computedBy() + " `Render()` only draws the frame from state; this page is gnoweb showing it, with no backend of ours. " +
		"This is " + what + ", machine [" + bx.ID + "](" + link("m/"+bx.ID) + ") running " + romName(r) + ", " + plural(bx.Moves, "move") +
		" in, last tx at height " + strconv.FormatInt(bx.LastTx, 10) + ", frame `" + m.FrameHash()[:12] + "`.\n\n")
	try := ""
	if k := freeKey(bx, m, r); k >= 0 { // a visitor without a wallet can still make a move, as a free preview
		try = `<gno-button href="` + link("m/"+bx.ID+"?preview="+strconv.Itoa(k)) + `" label="Try key ` + hexDigit(k) + keyLabel(r, k) + ` free, no wallet" variant="outline" /> `
	}
	b.WriteString(`<gno-button href="` + tx("Fork", "id", bx.ID, "into", "") + `" label="Fork this position" /> ` + try +
		`<gno-button href="` + link("m/"+bx.ID) + `" label="Open machine ` + bx.ID + `" variant="outline" />` + "\n\n")
	warnOnce(b, warned)
	b.WriteString("*White-hot: drawn by the last tx · amber: kept · hollow: erased · bezel: its height and frame hash, in the machine's own font (0x050).*\n\n")
}

// writeHow is the three-step strip under the hero.
func writeHow(b *strings.Builder) {
	b.WriteString("<gno-columns>\n\n**1 · Press.** A key is a link to a transaction: `Press(id, key, cycles)`.\n\n<gno-columns-sep>\n\n")
	b.WriteString("**2 · The chain runs it.** The GnoVM runs " + strconv.Itoa(defaultCycles) + " CHIP-8 cycles of `p/chip8` (all 35 opcodes decoded, 4 KB RAM) per keypress by default (a custom press on your own machine: up to " + group(maxCycles) + "; the shared arcade: at most " + strconv.Itoa(defaultCycles) + ") and stores the new machine.\n\n<gno-columns-sep>\n\n")
	b.WriteString("**3 · `Render()` draws it.** This page is the realm's `Render()`: each screen is an SVG built from the framebuffer in state. No backend of ours, no indexer.\n\n</gno-columns>\n\n")
}

// freeKey is the first key in the ROM's key map (or 5, 2, 4, 6, 8 without one;
// at most 4 tried) whose preview changes the frame, or -1: the hero's "try a
// key free" button links to that preview, so the first free move a visitor
// makes visibly does something. Each try is one DefaultCycles press on a copy
// of the machine, inside Render; nothing is written.
func freeKey(bx *Box, m *chip8.Machine, r *Rom) int {
	if stopped(m) {
		return -1
	}
	var cand []int
	if r != nil && r.KeyMap != "" {
		for _, f := range strings.Fields(r.KeyMap) {
			key, _, _ := strings.Cut(f, ":")
			if k := hexKey(key); k >= 0 {
				cand = append(cand, k)
			}
		}
	}
	if len(cand) == 0 {
		cand = []int{5, 2, 4, 6, 8}
	}
	now := m.FrameHash()
	for i, k := range cand {
		if i == 4 {
			break
		}
		p := bx.machine()
		p.Press(uint8(k), defaultCycles)
		if p.FrameHash() != now {
			return k
		}
	}
	return -1
}
