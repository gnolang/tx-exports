package chiptune

import (
	"encoding/base64"
	"strings"
)

// TrackColors are the piano-roll colors of each track.
var TrackColors = [NumTracks]string{"#f5a524", "#a78bfa", "#34d399", "#f87171"}

const (
	rollGutter = 36 // left margin for pitch labels
	rollCell   = 18 // width of one step
	rollHeader = 30 // title band
	drumRow    = 9  // height of one drum lane
)

// SVG draws the song as a piano roll: one row per pitch, one column per
// step, every track in its own color, and four drum lanes at the bottom.
func (s Song) SVG(title string) string {
	lo, hi := s.pitchRange()
	rows := hi - lo + 1
	rowH := 200 / rows
	if rowH > 12 {
		rowH = 12
	}
	if rowH < 5 {
		rowH = 5
	}
	width := rollGutter + Steps*rollCell + 8
	rollTop := rollHeader
	rollH := rows * rowH
	drumTop := rollTop + rollH + 10
	height := drumTop + 4*drumRow + 10

	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="` + itoa(width) + `" height="` + itoa(height) +
		`" viewBox="0 0 ` + itoa(width) + ` ` + itoa(height) + `" font-family="monospace">`)
	b.WriteString(`<rect width="100%" height="100%" rx="10" fill="#1c1410"/>`)
	b.WriteString(`<text x="12" y="20" font-size="13" fill="#fde68a">` + xmlEscape(title) + `</text>`)
	b.WriteString(`<text x="` + itoa(width-12) + `" y="20" font-size="11" fill="#d6c7b0" text-anchor="end">` +
		xmlEscape(s.KeyLabel()) + " · " + itoa(s.Tempo) + ` bpm</text>`)

	// pitch rows: shade black keys, label every C
	for p := lo; p <= hi; p++ {
		y := rollTop + (hi-p)*rowH
		if abcIsSharp[p%12] {
			b.WriteString(rect(rollGutter, y, Steps*rollCell, rowH, "#241a15", 0))
		}
		if p%12 == 0 {
			b.WriteString(`<text x="4" y="` + itoa(y+rowH-1) + `" font-size="9" fill="#8b7a66">C` + itoa(p/12-1) + `</text>`)
		}
	}
	// drum lanes
	drumNames := []string{"kick", "snare", "hat", "open"}
	for i, n := range drumNames {
		y := drumTop + i*drumRow
		b.WriteString(`<text x="4" y="` + itoa(y+drumRow-1) + `" font-size="8" fill="#8b7a66">` + n + `</text>`)
	}
	// vertical grid: beats and bar line
	for i := 0; i <= Steps; i++ {
		if i%4 != 0 {
			continue
		}
		col := "#3a2c23"
		if i%StepsPerBar == 0 {
			col = "#6b5442"
		}
		x := rollGutter + i*rollCell
		b.WriteString(`<line x1="` + itoa(x) + `" y1="` + itoa(rollTop) + `" x2="` + itoa(x) + `" y2="` +
			itoa(drumTop+4*drumRow) + `" stroke="` + col + `"/>`)
	}

	// notes, bass first so the lead is drawn on top
	for _, t := range []int{Bass, Harmony, Lead} {
		notes := s.MIDI(t)
		for i := 0; i < Steps; i++ {
			if notes[i] < 0 {
				continue
			}
			l := 1
			for i+l < Steps && notes[i+l] == Sustain {
				l++
			}
			y := rollTop + (hi-notes[i])*rowH
			b.WriteString(rect(rollGutter+i*rollCell+1, y+1, l*rollCell-2, rowH-1, TrackColors[t], 2))
		}
	}
	drums := s.Tracks[Drums]
	for i := 0; i < Steps; i++ {
		lane := strings.IndexByte("ksho", drums[i])
		if lane < 0 {
			continue
		}
		y := drumTop + lane*drumRow
		b.WriteString(rect(rollGutter+i*rollCell+3, y+1, rollCell-6, drumRow-2, TrackColors[Drums], 2))
	}
	b.WriteString(`</svg>`)
	return b.String()
}

// SVGImage returns the piano roll as a Markdown image with a base64 data
// URI, which gnoweb renders inline.
func (s Song) SVGImage(title string) string {
	enc := base64.StdEncoding.EncodeToString([]byte(s.SVG(title)))
	return "![" + mdAlt(title) + "](data:image/svg+xml;base64," + enc + ")"
}

// pitchRange returns the lowest and highest MIDI pitch to display: the
// melodic notes padded by two semitones, at least one octave tall.
func (s Song) pitchRange() (lo, hi int) {
	lo, hi = 127, 0
	for _, t := range []int{Lead, Harmony, Bass} {
		for _, n := range s.MIDI(t) {
			if n < 0 {
				continue
			}
			if n < lo {
				lo = n
			}
			if n > hi {
				hi = n
			}
		}
	}
	if lo > hi { // silent song: show the lead's home octave
		lo = s.Pitch(Lead, 0)
		hi = lo + 12
	}
	lo -= 2
	hi += 2
	for hi-lo < 12 {
		hi++
		lo--
	}
	return lo, hi
}

func rect(x, y, w, h int, fill string, rx int) string {
	r := `<rect x="` + itoa(x) + `" y="` + itoa(y) + `" width="` + itoa(w) + `" height="` + itoa(h) + `" fill="` + fill + `"`
	if rx > 0 {
		r += ` rx="` + itoa(rx) + `"`
	}
	return r + `/>`
}

func xmlEscape(s string) string {
	r := strings.NewReplacer("&", "&amp;", "<", "&lt;", ">", "&gt;", `"`, "&quot;", "'", "&#39;")
	return r.Replace(s)
}

func mdAlt(s string) string {
	r := strings.NewReplacer("[", "", "]", "", "\n", " ")
	return r.Replace(s)
}
