// Package tune defines the jukebox song format: a two-bar loop of five tracks
// (kick, snare, hat, bass, lead) on a 32-step grid of sixteenth notes.
//
// A tune is plain text, so it can be typed into gnokey, a gnoweb form or a
// wallet prompt:
//
//	bpm=112;key=A;scale=minor
//	kick=x...x...x...x...
//	snare=....x.......x...
//	hat=..x...x...x...x...
//	bass=1...1.5.4...4.3.
//	lead=5-3-1...3-5-6...
//
// Fields are separated by ";" or newlines. A 16-step track is repeated to
// fill both bars. Spaces and "|" inside a track are ignored, so bars can be
// written "x... x... | x... x...".
//
// Drum steps: "." rest, "x" hit, "X" accent.
// Melodic steps: "." rest, "1".."9" scale degree from the key, "-" hold the
// previous note. Degrees climb through the chosen scale and wrap into the next
// octave, so every note is in key: a loop can be odd, never out of tune.
//
// The package is stateless: any realm can import it to validate, play or draw
// jukebox songs.
package tune

import (
	"errors"
	"strconv"
	"strings"
)

const (
	// Steps is the number of sixteenth-note steps in one loop (two bars).
	Steps = 32
	// BeatsPerLoop is the number of quarter-note beats in one loop.
	BeatsPerLoop = Steps / 4
	// MinBPM and MaxBPM bound the tempo.
	MinBPM = 60
	MaxBPM = 180
	// MaxInputLen bounds the raw text accepted by Parse.
	MaxInputLen = 600
)

// Track names, in canonical order.
var Tracks = []string{"kick", "snare", "hat", "bass", "lead"}

// Scales maps a scale name to its intervals in semitones from the key.
var scaleIntervals = map[string][]int{
	"major":    {0, 2, 4, 5, 7, 9, 11},
	"minor":    {0, 2, 3, 5, 7, 8, 10},
	"dorian":   {0, 2, 3, 5, 7, 9, 10},
	"penta":    {0, 2, 4, 7, 9},
	"minpenta": {0, 3, 5, 7, 10},
}

// ScaleNames lists the accepted scale names in display order.
var ScaleNames = []string{"major", "minor", "dorian", "penta", "minpenta"}

var keyNames = []string{"C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"}

var flatKeys = map[string]int{"Db": 1, "Eb": 3, "Gb": 6, "Ab": 8, "Bb": 10}

var (
	ErrTooLong      = errors.New("tune: text is too long")
	ErrUnknownField = errors.New("tune: unknown field")
	ErrDuplicate    = errors.New("tune: field given twice")
	ErrBPM          = errors.New("tune: bpm must be a whole number from 60 to 180")
	ErrKey          = errors.New("tune: key must be a note name such as C, F# or Bb")
	ErrScale        = errors.New("tune: scale must be major, minor, dorian, penta or minpenta")
	ErrLength       = errors.New("tune: a track must have 16 or 32 steps")
	ErrDrumStep     = errors.New("tune: drum steps are . x or X")
	ErrMelodyStep   = errors.New("tune: melody steps are . - or 1-9")
	ErrHold         = errors.New("tune: a hold (-) must follow a note")
	ErrSilent       = errors.New("tune: the tune has no notes")
	ErrMissing      = errors.New("tune: bpm, key and scale are required")
)

// Tune is a validated loop. Every track holds exactly Steps characters.
type Tune struct {
	BPM   int
	Key   int // 0 = C ... 11 = B
	Scale string
	Kick  string
	Snare string
	Hat   string
	Bass  string
	Lead  string
}

// Parse reads and validates a tune from its text form.
func Parse(s string) (Tune, error) {
	var t Tune
	if len(s) > MaxInputLen {
		return t, ErrTooLong
	}
	seen := map[string]bool{}
	s = strings.ReplaceAll(s, "\r", "")
	fields := strings.FieldsFunc(s, func(r rune) bool { return r == ';' || r == '\n' })
	for _, f := range fields {
		f = strings.TrimSpace(f)
		if f == "" {
			continue
		}
		name, value, ok := cut(f)
		if !ok {
			return t, ErrUnknownField
		}
		name = strings.ToLower(strings.TrimSpace(name))
		value = strings.TrimSpace(value)
		if seen[name] {
			return t, ErrDuplicate
		}
		seen[name] = true

		var err error
		switch name {
		case "bpm":
			t.BPM, err = strconv.Atoi(value)
			if err != nil || t.BPM < MinBPM || t.BPM > MaxBPM {
				return t, ErrBPM
			}
		case "key":
			t.Key, err = parseKey(value)
		case "scale":
			value = strings.ToLower(value)
			if _, ok := scaleIntervals[value]; !ok {
				return t, ErrScale
			}
			t.Scale = value
		case "kick":
			t.Kick, err = parseDrum(value)
		case "snare":
			t.Snare, err = parseDrum(value)
		case "hat":
			t.Hat, err = parseDrum(value)
		case "bass":
			t.Bass, err = parseMelody(value)
		case "lead":
			t.Lead, err = parseMelody(value)
		default:
			return t, ErrUnknownField
		}
		if err != nil {
			return t, err
		}
	}
	if !seen["bpm"] || !seen["key"] || !seen["scale"] {
		return t, ErrMissing
	}
	rest := strings.Repeat(".", Steps)
	for _, p := range []*string{&t.Kick, &t.Snare, &t.Hat, &t.Bass, &t.Lead} {
		if *p == "" {
			*p = rest
		}
	}
	if t.Kick == rest && t.Snare == rest && t.Hat == rest && t.Bass == rest && t.Lead == rest {
		return t, ErrSilent
	}
	return t, nil
}

// MustParse is Parse for constants and tests: it panics on invalid input.
func MustParse(s string) Tune {
	t, err := Parse(s)
	if err != nil {
		panic(err)
	}
	return t
}

// String returns the canonical text form. Parse(t.String()) == t.
func (t Tune) String() string {
	var b strings.Builder
	b.WriteString("bpm=")
	b.WriteString(strconv.Itoa(t.BPM))
	b.WriteString(";key=")
	b.WriteString(KeyName(t.Key))
	b.WriteString(";scale=")
	b.WriteString(t.Scale)
	for i, tr := range t.tracks() {
		b.WriteString(";")
		b.WriteString(Tracks[i])
		b.WriteString("=")
		b.WriteString(tr)
	}
	return b.String()
}

// Track returns one track by name ("kick", "snare", "hat", "bass", "lead").
func (t Tune) Track(name string) string {
	for i, n := range Tracks {
		if n == name {
			return t.tracks()[i]
		}
	}
	return ""
}

func (t Tune) tracks() []string {
	return []string{t.Kick, t.Snare, t.Hat, t.Bass, t.Lead}
}

// LoopMs is the length of one loop in milliseconds.
func (t Tune) LoopMs() int64 {
	return int64(BeatsPerLoop) * 60000 / int64(t.BPM)
}

// PlayMs is the length of a jukebox play of the given number of loops.
func (t Tune) PlayMs(loops int) int64 {
	return int64(loops) * t.LoopMs()
}

// Notes counts the non-rest, non-hold steps of the whole tune.
func (t Tune) Notes() int {
	n := 0
	for _, tr := range t.tracks() {
		for i := 0; i < len(tr); i++ {
			c := tr[i]
			if c != '.' && c != '-' {
				n++
			}
		}
	}
	return n
}

// Semitone returns the semitone offset above the key for a scale degree
// (1-based). Degrees past the end of the scale continue in the next octave.
func Semitone(scale string, degree int) int {
	iv := scaleIntervals[scale]
	if len(iv) == 0 || degree < 1 {
		return 0
	}
	i := degree - 1
	return iv[i%len(iv)] + 12*(i/len(iv))
}

// MIDI returns the MIDI note number of a melodic step, or -1 for a rest or
// hold. The bass sits in octave 2, the lead in octave 4.
func (t Tune) MIDI(track string, step int) int {
	tr := t.Track(track)
	if step < 0 || step >= len(tr) {
		return -1
	}
	c := tr[step]
	if c < '1' || c > '9' {
		return -1
	}
	base := 60
	if track == "bass" {
		base = 36
	}
	return base + t.Key + Semitone(t.Scale, int(c-'0'))
}

// KeyName returns the display name of a key (sharps).
func KeyName(k int) string {
	if k < 0 || k >= len(keyNames) {
		return "?"
	}
	return keyNames[k]
}

// ScaleLabel returns a human label for a scale name.
func ScaleLabel(s string) string {
	switch s {
	case "penta":
		return "major pentatonic"
	case "minpenta":
		return "minor pentatonic"
	}
	return s
}

func parseKey(v string) (int, error) {
	for i, n := range keyNames {
		if strings.EqualFold(v, n) {
			return i, nil
		}
	}
	if len(v) == 2 {
		norm := strings.ToUpper(v[:1]) + strings.ToLower(v[1:])
		if k, ok := flatKeys[norm]; ok {
			return k, nil
		}
	}
	return 0, ErrKey
}

// clean drops the visual separators allowed inside a track.
func clean(v string) string {
	var b strings.Builder
	for i := 0; i < len(v); i++ {
		c := v[i]
		if c == ' ' || c == '|' || c == '\t' {
			continue
		}
		b.WriteByte(c)
	}
	return b.String()
}

func fill(v string) (string, error) {
	switch len(v) {
	case Steps:
		return v, nil
	case Steps / 2:
		return v + v, nil
	}
	return "", ErrLength
}

func parseDrum(v string) (string, error) {
	v, err := fill(clean(v))
	if err != nil {
		return "", err
	}
	for i := 0; i < len(v); i++ {
		switch v[i] {
		case '.', 'x', 'X':
		default:
			return "", ErrDrumStep
		}
	}
	return v, nil
}

func parseMelody(v string) (string, error) {
	v, err := fill(clean(v))
	if err != nil {
		return "", err
	}
	for i := 0; i < len(v); i++ {
		c := v[i]
		switch {
		case c == '.':
		case c >= '1' && c <= '9':
		case c == '-':
			if i == 0 || v[i-1] == '.' {
				return "", ErrHold
			}
		default:
			return "", ErrMelodyStep
		}
	}
	return v, nil
}

func cut(f string) (string, string, bool) {
	i := strings.IndexAny(f, "=:")
	if i < 0 {
		return "", "", false
	}
	return f[:i], f[i+1:], true
}
