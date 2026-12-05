package chiptune

import (
	"strconv"
	"strings"
)

// Palette holds the colours used by the piano roll, as hex "#rrggbb".
type Palette struct {
	Background string
	Grid       string
	Bar        string
	Channels   [NumChannels]string
	PlayHead   string
}

// DefaultPalette is a warm "tavern at night" theme that reads well on both
// light and dark gnoweb pages.
var DefaultPalette = Palette{
	Background: "#1d1b2f",
	Grid:       "#2a2842",
	Bar:        "#4a4670",
	Channels:   [NumChannels]string{"#ffc94d", "#ff7aa2", "#4fd1c5", "#b39dff"},
	PlayHead:   "#ffffff",
}

// SVGOptions controls the piano roll.
type SVGOptions struct {
	Width    int  // rendered width in CSS pixels; 0 means 720
	Height   int  // rendered height; 0 keeps the roll's own proportions
	PlayHead bool // add an animated play head that loops at the song's tempo
	Palette  *Palette
}

// Layout constants in viewBox units. A step is 4 units wide and a semitone 4
// units tall; the drum lane sits under the pitched area.
const (
	unitW   = 4
	unitH   = 4
	pad     = 2 // semitones of headroom above and below
	minRows = 12
)

// svgWriter writes the same document either as plain SVG or already
// percent-encoded for a data: URI. Encoding while writing, instead of in a
// second pass over the bytes, keeps the cost of a render low: a byte loop in
// the VM costs about four times as much gas as drawing the roll itself.
type svgWriter struct {
	b              strings.Builder
	lt, gt, sp, hs string
}

func newSVGWriter(encoded bool) *svgWriter {
	if encoded {
		w := &svgWriter{lt: "%3C", gt: "%3E", sp: "%20", hs: "%23"}
		w.b.WriteString("data:image/svg+xml;utf8,")
		return w
	}
	return &svgWriter{lt: "<", gt: ">", sp: " ", hs: "#"}
}

func (w *svgWriter) s(v string) { w.b.WriteString(v) }
func (w *svgWriter) i(v int)    { w.b.WriteString(strconv.Itoa(v)) }

// color writes a "#rrggbb" colour, encoding the hash.
func (w *svgWriter) color(c string) {
	if strings.HasPrefix(c, "#") {
		w.s(w.hs)
		c = c[1:]
	}
	w.s(c)
}

// attr writes ` name='`.
func (w *svgWriter) attr(name string) { w.s(w.sp + name + "='") }

func (w *svgWriter) rect(x, y, width, height int, fill, opacity string) {
	w.s(w.lt + "rect")
	w.attr("x")
	w.i(x)
	w.s("'")
	w.attr("y")
	w.i(y)
	w.s("'")
	w.attr("width")
	w.i(width)
	w.s("'")
	w.attr("height")
	w.i(height)
	w.s("'")
	w.attr("fill")
	w.color(fill)
	w.s("'")
	if opacity != "" {
		w.attr("opacity")
		w.s(opacity + "'")
	}
	w.s("/" + w.gt)
}

// path writes a filled or stroked path; d must not contain spaces.
func (w *svgWriter) path(fill, stroke, strokeWidth, d string) {
	if d == "" {
		return
	}
	w.s(w.lt + "path")
	if fill != "" {
		w.attr("fill")
		w.color(fill)
		w.s("'")
	}
	if stroke != "" {
		w.attr("stroke")
		w.color(stroke)
		w.s("'")
		w.attr("stroke-width")
		w.s(strokeWidth + "'")
	}
	w.attr("d")
	w.s(d + "'/" + w.gt)
}

// box appends a w×h rectangle at (x, y) to a path, using commas instead of
// spaces so the path data needs no encoding.
func box(d *strings.Builder, x, y, w, h int) {
	d.WriteString("M" + strconv.Itoa(x) + "," + strconv.Itoa(y) + "h" + strconv.Itoa(w) + "v" + strconv.Itoa(h) + "h-" + strconv.Itoa(w) + "z")
}

// SVG draws the song as a piano roll and returns a complete <svg> document.
func (s *Song) SVG(o SVGOptions) string {
	w := newSVGWriter(false)
	s.draw(w, o)
	return w.b.String()
}

// SVGDataURI draws the same piano roll, already encoded as a
// data:image/svg+xml URI, ready for ![alt](uri) in markdown.
func (s *Song) SVGDataURI(o SVGOptions) string {
	w := newSVGWriter(true)
	s.draw(w, o)
	return w.b.String()
}

func (s *Song) draw(w *svgWriter, o SVGOptions) {
	pal := o.Palette
	if pal == nil {
		pal = &DefaultPalette
	}
	width := o.Width
	if width <= 0 {
		width = 720
	}
	steps := s.Bars() * StepsPerBar
	if steps == 0 {
		steps = StepsPerBar
	}
	lo, hi, ok := s.PitchSpan()
	if !ok {
		lo, hi = 60, 60+minRows-1
	}
	lo -= pad
	hi += pad
	if hi-lo+1 < minRows {
		extra := minRows - (hi - lo + 1)
		lo -= extra / 2
		hi += extra - extra/2
	}
	pitchH := (hi - lo + 1) * unitH
	hasDrums := len(s.Tracks[Drums].Sounding()) > 0
	vbW := steps * unitW
	vbH := pitchH
	if hasDrums {
		vbH += (NumDrums + 1) * unitH
	}
	height := o.Height
	if height <= 0 {
		height = width * vbH / vbW
		if height < 60 {
			height = 60
		}
		if height > width {
			height = width
		}
	}

	w.s(w.lt + "svg")
	w.attr("xmlns")
	w.s("http://www.w3.org/2000/svg'")
	w.attr("width")
	w.i(width)
	w.s("'")
	w.attr("height")
	w.i(height)
	w.s("'")
	w.attr("viewBox")
	w.s("0" + w.sp + "0" + w.sp)
	w.i(vbW)
	w.s(w.sp)
	w.i(vbH)
	w.s("'")
	w.attr("preserveAspectRatio")
	w.s("none'" + w.gt)
	w.rect(0, 0, vbW, vbH, pal.Background, "")

	// Shade the black-key rows so the roll reads like a keyboard.
	var shade strings.Builder
	for p := lo; p <= hi; p++ {
		switch p % 12 {
		case 1, 3, 6, 8, 10:
			box(&shade, 0, (hi-p)*unitH, vbW, unitH)
		}
	}
	w.path(pal.Grid, "", "", shade.String())

	// Beat and bar lines.
	var beats, bars strings.Builder
	for x := 0; x <= steps; x += 4 {
		seg := "M" + strconv.Itoa(x*unitW) + ",0v" + strconv.Itoa(vbH)
		if x%StepsPerBar == 0 {
			bars.WriteString(seg)
		} else {
			beats.WriteString(seg)
		}
	}
	w.path("", pal.Grid, "0.5", beats.String())
	w.path("", pal.Bar, "1", bars.String())

	// Notes: bass first so the melody is drawn on top.
	for _, ch := range [3]Channel{Bass, Harmony, Lead} {
		var d strings.Builder
		for _, n := range s.Tracks[ch].Notes {
			if !n.IsRest() {
				box(&d, n.Start*unitW, (hi-n.Pitch)*unitH, n.Len*unitW-1, unitH-1)
			}
		}
		w.path(pal.Channels[ch], "", "", d.String())
	}
	if hasDrums {
		w.rect(0, pitchH, vbW, unitH, pal.Bar, "0.6")
		top := pitchH + unitH
		var d strings.Builder
		for _, n := range s.Tracks[Drums].Notes {
			if !n.IsRest() {
				// One row per drum sound: kick at the bottom, crash at the top.
				box(&d, n.Start*unitW, top+(NumDrums-1-n.Pitch)*unitH, unitW-1, unitH-1)
			}
		}
		w.path(pal.Channels[Drums], "", "", d.String())
	}
	if o.PlayHead {
		w.s(w.lt + "rect")
		w.attr("width")
		w.s("1'")
		w.attr("height")
		w.i(vbH)
		w.s("'")
		w.attr("fill")
		w.color(pal.PlayHead)
		w.s("'")
		w.attr("opacity")
		w.s("0.85'" + w.gt)
		w.s(w.lt + "animate")
		w.attr("attributeName")
		w.s("x'")
		w.attr("from")
		w.s("0'")
		w.attr("to")
		w.i(vbW)
		w.s("'")
		w.attr("dur")
		w.i(steps * 15000 / s.BPM)
		w.s("ms'")
		w.attr("repeatCount")
		w.s("indefinite'/" + w.gt + w.lt + "/rect" + w.gt)
	}
	w.s(w.lt + "/svg" + w.gt)
}
