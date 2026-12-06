// Package chiptune is a tiny, dependency-free music engine for Gno.
//
// A Song is four 32-step tracks written in a compact "tab" notation that is
// easy to type in a wallet, cheap to store on-chain and easy to diff:
//
//	Lead     "0-2-4-..7-6-4-2-0-......4-2-0..."   melodic: scale degrees
//	Harmony  "..."                                 melodic
//	Bass     "0---....4---....5---....4---...."    melodic, two octaves lower
//	Drums    "k.h.s.h.k.h.s.h.k.h.s.h.k.hks.ho"    k kick, s snare, h hat, o open hat
//
// Melodic symbols:
//
//	.        rest
//	-        hold the previous note one more step (sustain)
//	0-9 a-e  scale degree 0..14 (two octaves and one note of the song's scale)
//
// Because notes are scale degrees rather than absolute pitches, every pattern
// is always in key: change the song's key or scale and the whole song is
// transposed or re-moded instantly. The package converts songs to MIDI
// numbers, ABC notation (standard sheet music text), a JSON document for
// players, an SVG piano roll, and a unicode contour for previews.
//
// The package holds no state, so other realms can import it freely.
package chiptune

import (
	"errors"
	"strconv"
	"strings"
)

// Steps is the number of 16th-note steps per track (two 4/4 bars).
const Steps = 32

// StepsPerBar is the number of steps in one 4/4 bar.
const StepsPerBar = 16

// Track indexes.
const (
	Lead = iota
	Harmony
	Bass
	Drums
	NumTracks
)

// Special MIDI-array markers used by Song.MIDI.
const (
	Rest    = -1 // nothing sounds on this step
	Sustain = -2 // the previous note keeps sounding
)

// Tempo bounds in beats per minute.
const (
	MinTempo = 60
	MaxTempo = 200
)

// TrackNames are human-readable names, indexed by track.
var TrackNames = [NumTracks]string{"Lead", "Harmony", "Bass", "Drums"}

// trackOctave is the octave of scale degree 0 for each melodic track
// (MIDI octave numbering: C4 = 60).
var trackOctave = [NumTracks]int{5, 4, 3, 0}

// Errors returned by the validators.
var (
	ErrBadLength  = errors.New("pattern must be exactly 32 steps")
	ErrBadSymbol  = errors.New("pattern contains an invalid symbol")
	ErrBadSustain = errors.New("'-' (hold) must follow a note or another hold")
	ErrBadTrack   = errors.New("track must be 0 (lead), 1 (harmony), 2 (bass) or 3 (drums)")
	ErrBadKey     = errors.New("unknown key, use C C# D D# E F F# G G# A A# B (or flats like Bb)")
	ErrBadScale   = errors.New("unknown scale")
	ErrBadTempo   = errors.New("tempo must be between 60 and 200 BPM")
	ErrBadStep    = errors.New("step must be between 0 and 31")
)

// Scale is a named set of semitone offsets from the root.
type Scale struct {
	Name      string
	Intervals []int
	Mood      string
}

// scales lists the supported scales, in display order.
var scales = []Scale{
	{"major", []int{0, 2, 4, 5, 7, 9, 11}, "bright, festive"},
	{"minor", []int{0, 2, 3, 5, 7, 8, 10}, "melancholic"},
	{"dorian", []int{0, 2, 3, 5, 7, 9, 10}, "folk, tavern jig"},
	{"phrygian", []int{0, 1, 3, 5, 7, 8, 10}, "dark, desert"},
	{"harmonic", []int{0, 2, 3, 5, 7, 8, 11}, "mysterious, dungeon"},
	{"pentatonic", []int{0, 2, 4, 7, 9}, "can't play a wrong note"},
	{"minorpenta", []int{0, 3, 5, 7, 10}, "rock riff"},
	{"blues", []int{0, 3, 5, 6, 7, 10}, "bluesy"},
}

// Scales returns a copy of the supported scales.
func Scales() []Scale {
	out := make([]Scale, len(scales))
	copy(out, scales)
	return out
}

// FindScale returns the scale with the given (case-insensitive) name.
func FindScale(name string) (Scale, error) {
	name = strings.ToLower(strings.TrimSpace(name))
	for _, s := range scales {
		if s.Name == name {
			return s, nil
		}
	}
	return Scale{}, ErrBadScale
}

var sharpNames = []string{"C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"}

var flatAliases = map[string]int{"DB": 1, "EB": 3, "GB": 6, "AB": 8, "BB": 10}

// ParseKey converts a key name such as "D", "f#" or "Bb" into a pitch class
// (0 = C ... 11 = B).
func ParseKey(key string) (int, error) {
	k := strings.ToUpper(strings.TrimSpace(key))
	for i, n := range sharpNames {
		if n == k {
			return i, nil
		}
	}
	if pc, ok := flatAliases[k]; ok {
		return pc, nil
	}
	return 0, ErrBadKey
}

// KeyName returns the canonical (sharp) name of a pitch class.
func KeyName(pc int) string {
	return sharpNames[((pc%12)+12)%12]
}

// IsDrumSymbol reports whether c is a valid drum-track symbol.
func IsDrumSymbol(c byte) bool {
	return c == '.' || c == 'k' || c == 's' || c == 'h' || c == 'o'
}

// degreeOf returns the scale degree encoded by c, or -1 if c is not a degree.
func degreeOf(c byte) int {
	switch {
	case c >= '0' && c <= '9':
		return int(c - '0')
	case c >= 'a' && c <= 'e':
		return int(c-'a') + 10
	}
	return -1
}

// ValidateTrack checks that pattern is a well-formed 32-step pattern for the
// given track.
func ValidateTrack(track int, pattern string) error {
	if track < 0 || track >= NumTracks {
		return ErrBadTrack
	}
	if len(pattern) != Steps {
		return ErrBadLength
	}
	for i := 0; i < Steps; i++ {
		if err := validateSymbol(track, pattern, i); err != nil {
			return err
		}
	}
	return nil
}

// validateSymbol checks the symbol at step i in context.
func validateSymbol(track int, pattern string, i int) error {
	c := pattern[i]
	if track == Drums {
		if !IsDrumSymbol(c) {
			return ErrBadSymbol
		}
		return nil
	}
	if c == '.' || degreeOf(c) >= 0 {
		return nil
	}
	if c == '-' {
		if i == 0 || pattern[i-1] == '.' {
			return ErrBadSustain
		}
		return nil
	}
	return ErrBadSymbol
}

// SetStep returns pattern with the symbol at step replaced by sym, after
// validating the result. Clearing a note also clears the holds that followed
// it, so the pattern stays valid.
func SetStep(track int, pattern string, step int, sym string) (string, error) {
	if track < 0 || track >= NumTracks {
		return "", ErrBadTrack
	}
	if step < 0 || step >= Steps {
		return "", ErrBadStep
	}
	if len(sym) != 1 {
		return "", ErrBadSymbol
	}
	b := []byte(pattern)
	b[step] = sym[0]
	if sym[0] == '.' && track != Drums {
		for j := step + 1; j < Steps && b[j] == '-'; j++ {
			b[j] = '.'
		}
	}
	out := string(b)
	if err := ValidateTrack(track, out); err != nil {
		return "", err
	}
	return out, nil
}

// EmptyTrack is a silent 32-step pattern.
const EmptyTrack = "................................"

// Song is the musical content of a tune. It contains no ownership data.
type Song struct {
	Key    int    // pitch class of the root, 0 = C
	Scale  string // scale name, see Scales
	Tempo  int    // beats per minute
	Tracks [NumTracks]string
}

// NewSong returns an empty, validated song.
func NewSong(key, scale string, tempo int) (Song, error) {
	s := Song{Tempo: tempo, Scale: strings.ToLower(strings.TrimSpace(scale))}
	pc, err := ParseKey(key)
	if err != nil {
		return Song{}, err
	}
	s.Key = pc
	for i := range s.Tracks {
		s.Tracks[i] = EmptyTrack
	}
	if err := s.Validate(); err != nil {
		return Song{}, err
	}
	return s, nil
}

// Validate checks every field of the song.
func (s Song) Validate() error {
	if s.Key < 0 || s.Key > 11 {
		return ErrBadKey
	}
	if _, err := FindScale(s.Scale); err != nil {
		return err
	}
	if s.Tempo < MinTempo || s.Tempo > MaxTempo {
		return ErrBadTempo
	}
	for i, p := range s.Tracks {
		if err := ValidateTrack(i, p); err != nil {
			return errors.New(TrackNames[i] + ": " + err.Error())
		}
	}
	return nil
}

// KeyLabel returns a label like "D dorian".
func (s Song) KeyLabel() string {
	return KeyName(s.Key) + " " + s.Scale
}

// Pitch returns the MIDI note number of a scale degree on a melodic track.
func (s Song) Pitch(track, degree int) int {
	sc, err := FindScale(s.Scale)
	if err != nil {
		panic(err)
	}
	n := len(sc.Intervals)
	base := 12*(trackOctave[track]+1) + s.Key
	return base + sc.Intervals[degree%n] + 12*(degree/n)
}

// MIDI converts a melodic track to MIDI note numbers per step, using Rest
// and Sustain markers. For the drum track it returns General MIDI
// percussion notes (kick 36, snare 38, closed hat 42, open hat 46).
func (s Song) MIDI(track int) []int {
	out := make([]int, Steps)
	p := s.Tracks[track]
	for i := 0; i < Steps; i++ {
		c := p[i]
		switch {
		case c == '.':
			out[i] = Rest
		case c == '-':
			out[i] = Sustain
		case track == Drums:
			out[i] = drumNote(c)
		default:
			out[i] = s.Pitch(track, degreeOf(c))
		}
	}
	return out
}

func drumNote(c byte) int {
	switch c {
	case 'k':
		return 36
	case 's':
		return 38
	case 'h':
		return 42
	case 'o':
		return 46
	}
	return Rest
}

// NoteCount returns how many notes (onsets) the song contains.
func (s Song) NoteCount() int {
	n := 0
	for _, p := range s.Tracks {
		for i := 0; i < len(p); i++ {
			if p[i] != '.' && p[i] != '-' {
				n++
			}
		}
	}
	return n
}

// DurationMillis returns the length of one loop in milliseconds.
func (s Song) DurationMillis() int {
	// one step is a 16th note = a quarter of a beat
	return Steps * 60000 / (s.Tempo * 4)
}

// Contour returns an 8-level unicode sparkline of the lead melody, handy for
// previews in tables. Rests are shown as a thin space-like dot.
func (s Song) Contour() string {
	levels := []string{"▁", "▂", "▃", "▄", "▅", "▆", "▇", "█"}
	var b strings.Builder
	last := -1
	for i := 0; i < Steps; i++ {
		c := s.Tracks[Lead][i]
		d := degreeOf(c)
		switch {
		case d >= 0:
			last = d
		case c == '-' && last >= 0:
			// keep last
		default:
			last = -1
		}
		if last < 0 {
			b.WriteString("·")
			continue
		}
		b.WriteString(levels[last*7/14])
	}
	return b.String()
}

// itoa is a small helper to keep call sites short.
func itoa(n int) string { return strconv.Itoa(n) }
