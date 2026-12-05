package chiptune

import (
	"errors"
	"strconv"
	"strings"
)

// Limits shared by every channel.
const (
	StepsPerBar   = 16
	MaxSteps      = 512 // 32 bars
	MaxNoteLen    = 32
	DefaultLen    = 2
	MinBPM        = 60
	MaxBPM        = 220
	MaxTokens     = 512
	MaxLineLength = 4096
)

// Rest is the pitch value of a rest.
const Rest = -1

// Channel identifies one of the four voices.
type Channel int

const (
	Lead Channel = iota
	Harmony
	Bass
	Drums
	NumChannels
)

var channelNames = [NumChannels]string{"lead", "harmony", "bass", "drums"}

// String returns the lower-case channel name.
func (c Channel) String() string {
	if c < 0 || c >= NumChannels {
		return "channel(" + strconv.Itoa(int(c)) + ")"
	}
	return channelNames[c]
}

// PitchRange returns the inclusive MIDI range allowed on a pitched channel.
// Drums return (0, NumDrums-1).
func (c Channel) PitchRange() (lo, hi int) {
	switch c {
	case Lead, Harmony:
		return 48, 96 // C3..C7
	case Bass:
		return 28, 72 // E1..C5
	case Drums:
		return 0, NumDrums - 1
	}
	return 0, -1
}

// Drum sounds, in the order of their token letters "ksho c".
const (
	Kick = iota
	Snare
	ClosedHat
	OpenHat
	Crash
	NumDrums
)

const drumLetters = "kshoc"

var drumNames = [NumDrums]string{"kick", "snare", "closed hat", "open hat", "crash"}

// DrumName returns a readable name for a drum value.
func DrumName(d int) string {
	if d < 0 || d >= NumDrums {
		return "?"
	}
	return drumNames[d]
}

// Note is one event on a channel. Rests are kept so that Format can write the
// line back exactly; Start is derived from the lengths of earlier notes.
type Note struct {
	Pitch int // MIDI number, a drum value, or Rest
	Start int // in steps from the start of the song
	Len   int // in steps
}

// IsRest reports whether n is a rest.
func (n Note) IsRest() bool { return n.Pitch == Rest }

// End returns the first step after the note.
func (n Note) End() int { return n.Start + n.Len }

// Track is a parsed channel line.
type Track struct {
	Channel Channel
	Notes   []Note
	Steps   int // total length, rests included
}

// Sounding returns the notes that are not rests.
func (t Track) Sounding() []Note {
	out := make([]Note, 0, len(t.Notes))
	for _, n := range t.Notes {
		if !n.IsRest() {
			out = append(out, n)
		}
	}
	return out
}

// ParseError points at the token that could not be read.
type ParseError struct {
	Channel Channel
	Index   int // token index, 1-based, bar lines not counted
	Token   string
	Reason  string
}

func (e *ParseError) Error() string {
	return e.Channel.String() + ": token " + strconv.Itoa(e.Index) + " " +
		strconv.Quote(e.Token) + ": " + e.Reason
}

// ErrEmpty is returned by Song.Validate when no channel has a sounding note.
var ErrEmpty = errors.New("the song has no notes")

// Parse reads one channel line. An empty line is a valid, empty track.
func Parse(ch Channel, line string) (Track, error) {
	t := Track{Channel: ch}
	if ch < 0 || ch >= NumChannels {
		return t, errors.New("unknown channel")
	}
	if len(line) > MaxLineLength {
		return t, &ParseError{Channel: ch, Reason: "line is longer than " + strconv.Itoa(MaxLineLength) + " bytes"}
	}
	lo, hi := ch.PitchRange()
	idx := 0
	for _, tok := range strings.Fields(line) {
		if tok == "|" {
			continue
		}
		idx++
		if idx > MaxTokens {
			return t, &ParseError{Channel: ch, Index: idx, Token: tok, Reason: "too many tokens (max " + strconv.Itoa(MaxTokens) + ")"}
		}
		body, length := tok, DefaultLen
		if i := strings.IndexByte(tok, ':'); i >= 0 {
			body = tok[:i]
			n, err := strconv.Atoi(tok[i+1:])
			if err != nil || n < 1 || n > MaxNoteLen {
				return t, &ParseError{Channel: ch, Index: idx, Token: tok, Reason: "length must be a whole number from 1 to " + strconv.Itoa(MaxNoteLen)}
			}
			length = n
		}
		pitch := Rest
		if body != "." {
			var ok bool
			if ch == Drums {
				pitch, ok = parseDrum(body)
				if !ok {
					return t, &ParseError{Channel: ch, Index: idx, Token: tok, Reason: "drums use k, s, h, o, c or ."}
				}
			} else {
				pitch, ok = ParsePitch(body)
				if !ok {
					return t, &ParseError{Channel: ch, Index: idx, Token: tok, Reason: "not a note; write a letter, an optional # or b, and an octave, like C4 or F#3"}
				}
				if pitch < lo || pitch > hi {
					return t, &ParseError{Channel: ch, Index: idx, Token: tok, Reason: "out of range for " + ch.String() + " (" + PitchName(lo) + " to " + PitchName(hi) + ")"}
				}
			}
		}
		if t.Steps+length > MaxSteps {
			return t, &ParseError{Channel: ch, Index: idx, Token: tok, Reason: "the channel is longer than " + strconv.Itoa(MaxSteps/StepsPerBar) + " bars"}
		}
		t.Notes = append(t.Notes, Note{Pitch: pitch, Start: t.Steps, Len: length})
		t.Steps += length
	}
	return t, nil
}

func parseDrum(s string) (int, bool) {
	if len(s) != 1 {
		return 0, false
	}
	i := strings.IndexByte(drumLetters, s[0])
	return i, i >= 0
}

var semitones = [7]int{9, 11, 0, 2, 4, 5, 7} // A B C D E F G

// ParsePitch reads a note name such as "C4", "F#3" or "Bb5" and returns its
// MIDI number (C4 = 60). Octaves 0..8 are accepted.
func ParsePitch(s string) (int, bool) {
	if len(s) < 2 || len(s) > 3 {
		return 0, false
	}
	c := s[0]
	if c >= 'a' && c <= 'g' {
		c -= 'a' - 'A'
	}
	if c < 'A' || c > 'G' {
		return 0, false
	}
	semi := semitones[c-'A']
	rest := s[1:]
	if len(rest) == 2 {
		switch rest[0] {
		case '#':
			semi++
		case 'b':
			semi--
		default:
			return 0, false
		}
		rest = rest[1:]
	}
	if rest[0] < '0' || rest[0] > '8' {
		return 0, false
	}
	oct := int(rest[0] - '0')
	m := 12*(oct+1) + semi
	if m < 0 || m > 127 {
		return 0, false
	}
	return m, true
}

var sharpNames = [12]string{"C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"}

// PitchName writes a MIDI number as a note name with sharps, such as "C#4".
func PitchName(m int) string {
	if m < 0 || m > 127 {
		return "?"
	}
	return sharpNames[m%12] + strconv.Itoa(m/12-1)
}

// Format writes a track back in canonical form: sharps instead of flats, the
// default length left out, and a bar line wherever a bar boundary falls
// between two tokens.
func Format(t Track) string {
	var b strings.Builder
	for i, n := range t.Notes {
		if i > 0 {
			if n.Start%StepsPerBar == 0 {
				b.WriteString(" | ")
			} else {
				b.WriteByte(' ')
			}
		}
		switch {
		case n.IsRest():
			b.WriteByte('.')
		case t.Channel == Drums:
			b.WriteByte(drumLetters[n.Pitch])
		default:
			b.WriteString(PitchName(n.Pitch))
		}
		if n.Len != DefaultLen {
			b.WriteByte(':')
			b.WriteString(strconv.Itoa(n.Len))
		}
	}
	return b.String()
}

// Transpose shifts every sounding note by semi semitones. It fails without
// changing anything if a note would leave the channel's range. Drums are
// returned unchanged.
func Transpose(t Track, semi int) (Track, error) {
	if t.Channel == Drums || semi == 0 {
		return t, nil
	}
	lo, hi := t.Channel.PitchRange()
	out := t
	out.Notes = make([]Note, len(t.Notes))
	for i, n := range t.Notes {
		if !n.IsRest() {
			n.Pitch += semi
			if n.Pitch < lo || n.Pitch > hi {
				return t, errors.New(t.Channel.String() + ": transposing by " + strconv.Itoa(semi) + " leaves the range " + PitchName(lo) + " to " + PitchName(hi))
			}
		}
		out.Notes[i] = n
	}
	return out, nil
}
