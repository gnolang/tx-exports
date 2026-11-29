package sandiwara

// Rendering, part 3 of 3: the card table.
//
// seatMap draws the game as a felt table with one card per seat, and seatGrid
// emits the same state as a markdown table. Both are generated from the same
// Game, so a screenshot and a `grep` cannot disagree.
//
// # What the cards are allowed to say
//
// The whole integrity claim of this realm is that a role is unknowable until
// the dealer opens the envelope and the realm checks it. The board therefore
// draws every seat face down — a patterned back — until the game reaches DONE.
// The gate is the phase, not "an envelope record exists": RevealRole publishes
// one envelope per transaction, and a half-open map is not a verified one.
// Flipping the whole table at once, only after the realm has checked every
// envelope against the sealed root, keeps the picture exactly as strong as the
// proof behind it.
//
// A disputed game still shows the cards face up, with a red edge. The dealer
// did publish those claims; hiding them would hide the evidence.
//
// # What this file is allowed to decide
//
// Drawing and label mapping, nothing else. Whether a seat has acted, owes an
// action, is absent or is dead is answered by methods on Seat and Game; this
// file chooses words and colours for those answers. That split is why a dead
// seat can no longer read WAITING on the chip while its halo correctly stays
// still: both read Seat.OwesAction, so they cannot disagree.
//
// # Determinism
//
// Nothing here reads the block height, a timestamp, or a random number. The
// same Game always produces the same bytes, which is what lets the filetest
// pin the pages.

import (
	"math"
	"strconv"
	"strings"

	"gno.land/p/nt/svg/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Card geometry, in SVG user units.
const (
	cardW = 128
	cardH = 116

	cardPad = 8 // inner padding on every card
	tblPad  = 16
	cardGap = 16 // clear space between adjacent cards
)

// Chip metrics. Labels are 9px monospace, whose advance is 0.6em.
const (
	chipFont = 9.0
	chipAdv  = 0.6
	chipPad  = 12
	chipH    = 14
)

// Row baselines inside a card, measured down from its top edge.
const (
	rowSeat = 18
	rowAddr = 33
	rowStat = 39 // top of the status chip
	rowAct  = 57 // top of the action chip
	rowBand = 77 // top of the face-down / role band
)

// CSS class names used by the stylesheet in cardCSS.
const (
	clsWait = "w" // a seat that still owes an action this phase
	clsGlow = "g" // the open-phase ring around the felt
)

// --- the seat map ----------------------------------------------------------

// seatMap draws the table: a felt circle with the phase banner in the middle
// and one card per seat around it.
func seatMap(g *Game) string {
	n := len(g.Seats)
	r := seatRadius(n)

	w := 2*r + cardW + 2*tblPad
	h := 2*r + cardH + 2*tblPad
	cx := w / 2
	cy := h / 2

	c := svg.NewCanvas(w, h).WithViewBox(0, 0, w, h)
	cardCSS(c)
	c.Append(svg.NewRectangle(0, 0, w, h, colBackground))

	fr := feltRadius(r)
	c.Append(svg.NewCircle(cx, cy, fr, colFelt))
	edge := svg.NewCircle(cx, cy, fr, "none")
	edge.Attr.Stroke = colFeltEdge
	edge.Attr.StrokeWidth = "3"
	c.Append(edge)
	inner := svg.NewCircle(cx, cy, fr-9, "none")
	inner.Attr.Stroke = colFeltEdge
	inner.Attr.StrokeWidth = "1"
	c.Append(inner)

	// A slow glow while a phase is open is the only motion that implies the
	// table is waiting for somebody. It implies no deadline, because the
	// realm's deadline is a block height and not a countdown a player could
	// read off this picture.
	if phaseOpen(g.Phase) {
		glow := svg.NewCircle(cx, cy, fr+5, "none")
		glow.Attr.Stroke = colAccent
		glow.Attr.StrokeWidth = "2"
		glow.Attr.Class = clsGlow
		c.Append(glow)
	}

	drawBanner(c, g, cx, cy, fr)

	for i := range g.Seats {
		a := -math.Pi/2 + 2*math.Pi*float64(i)/float64(n)
		fr := float64(r)
		sx := cx + int(math.Round(fr*math.Cos(a)))
		sy := cy + int(math.Round(fr*math.Sin(a)))
		drawCard(c, g, i, sx-cardW/2, sy-cardH/2)
	}

	return c.Render(ufmt.Sprintf("table %d, phase %s, %d of %d seats, %s",
		g.ID, g.Phase.String(), seatsFilled(g), g.MaxPlyrs, phaseBannerText(g)))
}

// drawBanner draws the phase name, the real progress read, and a progress bar
// on the felt.
func drawBanner(c *svg.Canvas, g *Game, cx, cy, fr int) {
	phase := g.Phase.String()
	txt(c, centreX(cx, phase, 26), cy-8, phase, colAccent, "p")

	banner := phaseBannerText(g)
	if banner != "" {
		txt(c, centreX(cx, banner, 11), cy+16, banner, colMuted, "q")
	}

	_, done, total := phaseProgress(g)
	if total <= 0 {
		return
	}
	// Progress bar: the track is the whole width, the fill is the fraction the
	// state actually reports. Never rounded up, so a bar that looks full means
	// the phase really is finished.
	bw := fr * 4 / 5
	bx := cx - bw/2
	by := cy + 30

	track := svg.NewRectangle(bx, by, bw, 6, colBand)
	track.RX, track.RY = 3, 3
	track.Attr.Stroke = colFeltEdge
	track.Attr.StrokeWidth = "1"
	c.Append(track)

	fillW := bw * done / total
	if fillW > 0 {
		fill := svg.NewRectangle(bx, by, fillW, 6, colAccent)
		fill.RX, fill.RY = 3, 3
		c.Append(fill)
	}
}

// drawCard renders one seat as a card at (x, y).
func drawCard(c *svg.Canvas, g *Game, i, x, y int) {
	s := &g.Seats[i]
	face := seatFace(g, i)

	fill := colCardBack
	switch {
	case face != "":
		fill = colSeatAlive
	case !s.Alive:
		fill = colSeatDead
	}

	// A seat that still owes an action gets a pulsing halo, drawn under the
	// card so the card's own edge stays crisp.
	//
	// The halo is only drawn in a phase that asks seats for something: a table
	// in LOBBY or REVEAL is waiting on the dealer, not on a seat, and a finished
	// table is waiting on nobody. That is a drawing rule, so it lives here; the
	// question "does this seat owe an action?" is answered by the Seat.
	if g.Phase.AcceptsSeatActions() && s.OwesAction(g.Phase) {
		halo := svg.NewRectangle(x-4, y-4, cardW+8, cardH+8, "none")
		halo.RX, halo.RY = 14, 14
		halo.Attr.Stroke = colWarn
		halo.Attr.StrokeWidth = "2"
		halo.Attr.Class = clsWait
		c.Append(halo)
	}

	card := svg.NewRectangle(x, y, cardW, cardH, fill)
	card.RX, card.RY = 10, 10
	card.Attr.Stroke = colStroke
	card.Attr.StrokeWidth = "1.5"
	c.Append(card)

	txt(c, x+cardPad, y+rowSeat, "#"+strconv.Itoa(i), colMuted, "n")
	if s.Addr == g.Dealer {
		txt(c, x+cardW-cardPad-8, y+rowSeat, "D", colWarn, "n")
	}

	txt(c, x+cardPad, y+rowAddr, seatLabel(s.Addr), colText, "s")

	label, fg, bg := statusChip(s)
	chip(c, x+cardPad, y+rowStat, label, fg, bg)

	label, fg, bg = actionChip(g, s)
	chip(c, x+cardPad, y+rowAct, label, fg, bg)

	// The band is the face of the card: a card back while it is sealed, the
	// dealer's claimed role once the whole table has been verified.
	bx, by := x+cardPad, y+rowBand
	bw := cardW - 2*cardPad
	bh := cardH - rowBand - cardPad

	band := svg.NewRectangle(bx, by, bw, bh, colBand)
	band.RX, band.RY = 6, 6
	band.Attr.Stroke = colStroke
	band.Attr.StrokeWidth = "1"
	if face != "" && g.Disputed {
		band.Attr.Stroke = colBad
		band.Attr.StrokeWidth = "1.5"
	}
	c.Append(band)

	if face == "" {
		c.Append(cardBackPattern(bx, by, bw, bh, cosmeticOf(s.Addr).CardBack))
		return
	}
	txt(c, centreX(bx+bw/2, face, 10), by+bh-8, face, colAccent, "r")
}

// seatLabel is the short address, or the seat's unlocked title when it has one.
//
// The title is user text that has already been restricted at SetTitle and is
// escaped again here, because the renderer must not rely on a future writer
// remembering the first guard.
func seatLabel(addr address) string {
	t := cosmeticOf(addr).Title
	if t == "" {
		return shortAddr(addr)
	}
	return xmlText(t, 16)
}

// cardBackPattern is the face-down card back. The style is one of the three
// names in cardBackStyles; anything else falls back to the default.
//
// Every pattern is drawn with one or two elements. Twelve cards each holding a
// dozen separate shapes would cost more bytes than the rest of the picture, and
// a simple repeating motif reads as a card back at a glance.
func cardBackPattern(bx, by, bw, bh int, style string) svg.Elem {
	switch style {
	case "stars":
		return starBack(bx, by, bw, bh)
	case "flame":
		return flameBack(bx, by, bw, bh)
	}
	return wovenBack(bx, by, bw, bh)
}

// wovenBack is the default card back: one zigzag woven across the band.
func wovenBack(bx, by, bw, bh int) svg.Elem {
	const step = 8
	var b strings.Builder
	up := true
	for x := 0; x <= bw; x += step {
		if x != 0 {
			b.WriteString(" ")
		}
		y := by + bh - 3
		if up {
			y = by + 3
		}
		b.WriteString(ufmt.Sprintf("%d,%d", bx+x, y))
		up = !up
	}
	p := svg.NewPolyline(b.String(), "none")
	p.Attr.Stroke = colStroke
	p.Attr.StrokeWidth = "1"
	return p
}

// starBack is a grid of small dots: a cheap, regular pattern that reads as
// "this is the back of a card" and nothing more.
func starBack(bx, by, bw, bh int) svg.Elem {
	g := svg.NewGroup("none")
	cols, rows := 5, 2
	for r := 0; r < rows; r++ {
		for col := 0; col < cols; col++ {
			x := bx + 12 + col*(bw-24)/(cols-1)
			y := by + 10 + r*(bh-20)
			c := svg.NewCircle(x, y, 2, colStroke)
			g.Append(c)
		}
	}
	return g
}

// flameBack is three short vertical strokes with a bend, suggesting flame
// without a path string long enough to matter.
func flameBack(bx, by, bw, bh int) svg.Elem {
	g := svg.NewGroup("none")
	for i := 0; i < 3; i++ {
		x := bx + bw/4 + i*bw/4
		var b strings.Builder
		b.WriteString(ufmt.Sprintf("%d,%d %d,%d %d,%d %d,%d",
			x, by+bh-4,
			x-3, by+bh/2,
			x+3, by+bh/3,
			x, by+4))
		p := svg.NewPolyline(b.String(), "none")
		p.Attr.Stroke = colStroke
		p.Attr.StrokeWidth = "1.2"
		g.Append(p)
	}
	return g
}

// --- chips -----------------------------------------------------------------

// statusChip is the seat's standing at the table: the same facts Seat reports,
// drawn as a word.
func statusChip(s *Seat) (label, fg, bg string) {
	switch {
	case s.IsAbsent():
		return "ABSENT", colWarn, colChipAbsent
	case !s.Alive:
		return "ELIMINATED", colBad, colChipDead
	}
	return "ALIVE", colGood, colChipAlive
}

// actionChip is what the seat has done in the current phase, as a label. It
// reports the commitment, never the action: "COMMITTED" is public during NIGHT,
// and what was committed is not.
//
// This is a pure mapping from state to label. The rules it reads live on Seat and
// Game, so the chip cannot disagree with the halo or the banner: a seat that owes
// nothing is never labelled WAITING.
func actionChip(g *Game, s *Seat) (label, fg, bg string) {
	switch {
	case !s.Alive:
		// The dead owe nothing and can never act. Saying WAITING here would tell
		// the table it is waiting on a seat that will not move; saying REVEALED
		// would report an action in a phase the seat is not part of.
		if s.IsAbsent() {
			return "ABSENT", colWarn, colChipAbsent
		}
		return "ELIMINATED", colBad, colChipDead
	case s.OwesAction(g.Phase):
		return "WAITING", colMuted, colChipWait
	case s.HasRevealed(g.Phase):
		return "REVEALED", colAccent, colChipOpen
	}
	return "COMMITTED", colGood, colChipAlive
}

// chip draws one rounded label and returns its width.
func chip(c *svg.Canvas, x, y int, label, fg, bg string) int {
	w := chipWidth(label)
	r := svg.NewRectangle(x, y, w, chipH, bg)
	r.RX, r.RY = chipH/2, chipH/2
	c.Append(r)
	txt(c, x+chipPad/2, y+chipH-4, label, fg, "s")
	return w
}

// chipWidth is the width a chip needs for its label, in user units.
func chipWidth(label string) int {
	return int(float64(len(label))*chipFont*chipAdv) + chipPad
}

// txt appends one text element with a stylesheet class instead of an inline
// style, so the font is declared once for the whole picture.
func txt(c *svg.Canvas, x, y int, s, fill, class string) {
	t := svg.NewText(x, y, s, fill)
	t.Attr.Class = class
	c.Append(t)
}

// centreX is the x that centres s on cx. svg/v0 has no text-anchor, so the
// offset is computed here from the monospace advance.
func centreX(cx int, s string, size float64) int {
	return cx - int(float64(len(s))*size*chipAdv)/2
}

// --- layout ----------------------------------------------------------------

// seatRadius places the seats far enough apart that no two cards overlap.
//
// A card is a rectangle, so the chord between two adjacent seats is not enough
// on its own: neighbours near the top and bottom of the circle are offset in
// both x and y, and their axis-aligned boxes can still touch. The safe bound
// treats each card as the circle that circumscribes it — half the diagonal —
// and asks for a chord of two such radii plus the gap. That holds for every
// rotation, so no table size produces a collision.
//
// Small tables are clamped up to a minimum so a five-player table still looks
// like a table, and large ones are clamped down so the picture stays a sane
// size.
func seatRadius(n int) int {
	const (
		minR = 190
		maxR = 380
	)
	r := float64(minR)
	if n > 1 {
		halfDiag := math.Sqrt(float64(cardW*cardW+cardH*cardH)) / 2
		r = (2*halfDiag + cardGap) / (2 * math.Sin(math.Pi/float64(n)))
	}
	if r < minR {
		r = minR
	}
	if r > maxR {
		r = maxR
	}
	return int(math.Round(r))
}

// feltRadius is the felt circle inside the ring of cards. The clearance uses
// the card's half width rather than its half height, because the cards at the
// three and nine o'clock positions reach sideways.
func feltRadius(r int) int {
	fr := r - cardW/2 - 12
	if fr < 60 {
		fr = 60
	}
	return fr
}

// phaseOpen reports whether a phase is waiting on somebody, which is when the
// banner glows.
func phaseOpen(p Phase) bool {
	switch p {
	case PhaseLobby, PhaseNight, PhaseDawn, PhaseVote, PhaseReveal:
		return true
	}
	return false
}

// seatFace returns the role to draw face up for seat i, or "" to keep the card
// face down. See the file comment for why the gate is PhaseDone.
func seatFace(g *Game, i int) string {
	if g.Phase != PhaseDone {
		return ""
	}
	if i < 0 || i >= len(g.Revealed) {
		return ""
	}
	if len(g.Revealed[i].Leaf) == 0 {
		return ""
	}
	return xmlText(g.Revealed[i].Role, 14)
}

// --- phase banner ----------------------------------------------------------

// phaseProgress is the real read for the current phase: what has happened out
// of how much is needed. It is computed from state on every render, never
// estimated, and returns an empty label when the phase has no countable work.
func phaseProgress(g *Game) (label string, done, total int) {
	switch g.Phase {
	case PhaseLobby:
		return "seats", seatsFilled(g), g.MinPlyrs
	case PhaseNight:
		return "committed", g.CountActed(PhaseNight), g.LivingCount()
	case PhaseVote:
		return "committed", g.CountActed(PhaseVote), g.LivingCount()
	case PhaseReveal:
		return "envelopes open", envelopesOpened(g), len(g.Seats)
	}
	return "", 0, 0
}

// phaseBannerText is the one line under the phase name on the felt.
func phaseBannerText(g *Game) string {
	switch g.Phase {
	case PhaseDone:
		if g.Disputed {
			return "dealer disputed"
		}
		return "verified"
	case PhaseSeal:
		return "the lobby is closed"
	}
	label, done, total := phaseProgress(g)
	if label == "" {
		return ""
	}
	return ufmt.Sprintf("%d of %d %s", done, total, label)
}

// --- stylesheet ------------------------------------------------------------

// cardCSS installs the whole stylesheet: one font for the picture, two
// animations, and a reduced-motion opt-out. It is well under a kilobyte and is
// identical for every game, so it costs the same whether a table has five
// seats or twelve.
func cardCSS(c *svg.Canvas) {
	c.AddStyle("@keyframes swait", "0%,100%{opacity:1}50%{opacity:.2}")
	c.AddStyle("@keyframes sglow", "0%,100%{opacity:.25}50%{opacity:1}")
	c.AddStyle("@media (prefers-reduced-motion:reduce)", ".w,.g{animation:none}")
	c.AddStyle(".w", "animation:swait 2.6s ease-in-out infinite")
	c.AddStyle(".g", "animation:sglow 3.4s ease-in-out infinite")
	c.AddStyle("text", "font-family:ui-monospace,SFMono-Regular,Menlo,monospace")
	c.AddStyle(".n", "font-size:12px")
	c.AddStyle(".s", "font-size:9px")
	c.AddStyle(".p", "font-size:26px;font-weight:700")
	c.AddStyle(".q", "font-size:11px")
	c.AddStyle(".r", "font-size:10px")
}

// --- the text grid ---------------------------------------------------------

// seatGrid is the same information as the SVG, as a markdown table. The SVG is
// the thing a human looks at; the table is the thing a screen reader, a diff,
// and `grep` can read. Both are generated from the same state, so they cannot
// disagree.
func seatGrid(g *Game) string {
	var b strings.Builder
	b.WriteString("| seat | player | status | this phase |\n")
	b.WriteString("|---|---|---|---|\n")
	for i := range g.Seats {
		s := &g.Seats[i]
		b.WriteString("| " + strconv.Itoa(i) + " | `" + shortAddr(s.Addr) + "` | ")
		if s.Alive {
			b.WriteString("alive")
		} else {
			b.WriteString("dead")
		}
		b.WriteString(" | ")
		switch {
		case s.IsAbsent():
			b.WriteString("absent")
		case s.HasActed(g.Phase):
			b.WriteString("submitted")
		default:
			b.WriteString("not submitted")
		}
		b.WriteString(" |\n")
	}
	return b.String()
}

// --- XML safety ------------------------------------------------------------

// xmlText makes an attacker-supplied string safe to put inside an SVG <text>
// element, and truncates it so one absurd role name cannot stretch the picture.
//
// Roles come from the dealer, who is exactly the party this realm does not
// trust. A role of "</text><script>..." would otherwise break the document.
func xmlText(s string, max int) string {
	var b strings.Builder
	n := 0
	for _, r := range s {
		if n >= max {
			b.WriteString("…")
			break
		}
		if r < 0x20 || r == 0x7f {
			continue
		}
		n++
		switch r {
		case '&':
			b.WriteString("&amp;")
		case '<':
			b.WriteString("&lt;")
		case '>':
			b.WriteString("&gt;")
		case '"':
			b.WriteString("&quot;")
		case '\'':
			b.WriteString("&apos;")
		default:
			b.WriteRune(r)
		}
	}
	return b.String()
}
