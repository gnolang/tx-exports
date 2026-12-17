package tune

import (
	"encoding/base64"
	"strconv"
	"strings"
)

// Palette holds the colours of a drawn score.
type Palette struct {
	Background string
	Lane       string
	Grid       string
	Bar        string
	Label      string
	Drum       string
	Accent     string
	Bass       string
	Lead       string
	Rest       string
}

// DefaultPalette is the jukebox's own look: a dark booth with brass notes.
var DefaultPalette = Palette{
	Background: "#120f0c",
	Lane:       "#1c1712",
	Grid:       "#2a231b",
	Bar:        "#4a3c2c",
	Label:      "#8f7d66",
	Drum:       "#f2e4cc",
	Accent:     "#ffb000",
	Bass:       "#ff6a2b",
	Lead:       "#ffb000",
	Rest:       "#3a3026",
}

const (
	scoreW     = 640
	scoreH     = 236
	labelW     = 64
	padR       = 14
	drumTop    = 14
	drumLane   = 22
	bassTop    = 90
	bassH      = 60
	leadTop    = 160
	leadH      = 62
	stepsWidth = scoreW - labelW - padR
)

// Score draws the tune as an SVG piano roll: three drum lanes over a bass
// lane and a lead lane, bar line in the middle.
func (t Tune) Score(p Palette) string {
	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="`)
	b.WriteString(itoa(scoreW))
	b.WriteString(`" height="`)
	b.WriteString(itoa(scoreH))
	b.WriteString(`" viewBox="0 0 `)
	b.WriteString(itoa(scoreW))
	b.WriteString(" ")
	b.WriteString(itoa(scoreH))
	b.WriteString(`" font-family="ui-sans-serif,system-ui,sans-serif" font-size="10" font-weight="700" letter-spacing="1.2">`)
	rect(&b, 0, 0, scoreW*100, scoreH*100, 0, p.Background, "")

	// Lanes and labels.
	lanes := []struct {
		label string
		top   int
		h     int
	}{
		{"KICK", drumTop, drumLane - 4},
		{"SNARE", drumTop + drumLane, drumLane - 4},
		{"HAT", drumTop + 2*drumLane, drumLane - 4},
		{"BASS", bassTop, bassH},
		{"LEAD", leadTop, leadH},
	}
	for _, l := range lanes {
		rect(&b, labelW*100, l.top*100, stepsWidth*100, l.h*100, 300, p.Lane, "")
		b.WriteString(`<text x="12" y="`)
		b.WriteString(itoa(l.top + l.h/2 + 4))
		b.WriteString(`" fill="`)
		b.WriteString(p.Label)
		b.WriteString(`">`)
		b.WriteString(l.label)
		b.WriteString(`</text>`)
	}

	// Beat lines every quarter note, a stronger line at the bar.
	for s := 4; s < Steps; s += 4 {
		col := p.Grid
		w := 100
		if s == Steps/2 {
			col = p.Bar
			w = 200
		}
		x := stepX100(s) - w/2
		rect(&b, x, (drumTop-4)*100, w, (leadTop+leadH-drumTop+8)*100, 0, col, "")
	}

	// Drums.
	drums := []string{t.Kick, t.Snare, t.Hat}
	for li, tr := range drums {
		top := drumTop + li*drumLane
		for s := 0; s < len(tr) && s < Steps; s++ {
			cx := stepX100(s) + stepW100()/2
			cy := (top + (drumLane-4)/2) * 100
			switch tr[s] {
			case 'x':
				rect(&b, cx-450, cy-450, 900, 900, 200, p.Drum, "")
			case 'X':
				rect(&b, cx-600, cy-600, 1200, 1200, 250, p.Accent, "")
			default:
				rect(&b, cx-100, cy-100, 200, 200, 100, p.Rest, "")
			}
		}
	}

	// Melodic lanes.
	t.drawMelody(&b, t.Bass, bassTop, bassH, p.Bass)
	t.drawMelody(&b, t.Lead, leadTop, leadH, p.Lead)

	b.WriteString(`</svg>`)
	return b.String()
}

func (t Tune) drawMelody(b *strings.Builder, tr string, top, h int, col string) {
	for s := 0; s < len(tr) && s < Steps; s++ {
		c := tr[s]
		if c < '1' || c > '9' {
			continue
		}
		n := 1
		for s+n < len(tr) && tr[s+n] == '-' {
			n++
		}
		deg := int(c - '0')
		// Degree 1 sits at the bottom of the lane, degree 9 at the top.
		noteH := 600
		y := (top+h)*100 - 400 - (deg-1)*((h*100-noteH-800)/8) - noteH
		x := stepX100(s) + 150
		w := n*stepW100() - 300
		rect(b, x, y, w, noteH, 300, col, "")
	}
}

// ScoreMarkdown returns the score as a markdown image, ready for Render.
func (t Tune) ScoreMarkdown(alt string, p Palette) string {
	return "![" + alt + "](data:image/svg+xml;base64," +
		base64.StdEncoding.EncodeToString([]byte(t.Score(p))) + ")"
}

// stepW100 is the width of one step, in hundredths of a pixel.
func stepW100() int {
	return stepsWidth * 100 / Steps
}

func stepX100(s int) int {
	return labelW*100 + s*stepW100()
}

// rect writes a rounded rectangle. Coordinates are in hundredths of a pixel,
// so the drawing stays exact with integer maths.
func rect(b *strings.Builder, x, y, w, h, r int, fill, extra string) {
	b.WriteString(`<rect x="`)
	b.WriteString(fixed(x))
	b.WriteString(`" y="`)
	b.WriteString(fixed(y))
	b.WriteString(`" width="`)
	b.WriteString(fixed(w))
	b.WriteString(`" height="`)
	b.WriteString(fixed(h))
	if r > 0 {
		b.WriteString(`" rx="`)
		b.WriteString(fixed(r))
	}
	b.WriteString(`" fill="`)
	b.WriteString(fill)
	b.WriteString(`"`)
	b.WriteString(extra)
	b.WriteString(`/>`)
}

// fixed formats hundredths as a decimal ("1234" -> "12.34").
func fixed(v int) string {
	neg := v < 0
	if neg {
		v = -v
	}
	s := itoa(v / 100)
	if f := v % 100; f != 0 {
		frac := itoa(f)
		if f < 10 {
			frac = "0" + frac
		}
		s += "." + strings.TrimRight(frac, "0")
	}
	if neg {
		return "-" + s
	}
	return s
}

func itoa(v int) string { return strconv.Itoa(v) }
