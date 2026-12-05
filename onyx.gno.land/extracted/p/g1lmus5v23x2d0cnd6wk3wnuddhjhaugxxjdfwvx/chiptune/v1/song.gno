package chiptune

import (
	"errors"
	"strconv"
)

// Song is a validated four-channel tune.
type Song struct {
	BPM    int
	Tracks [NumChannels]Track
}

// NewSong parses the four channel lines and checks the tempo. It returns the
// first error found, so a form can show the user what to fix.
func NewSong(bpm int, lead, harmony, bass, drums string) (*Song, error) {
	if bpm < MinBPM || bpm > MaxBPM {
		return nil, errors.New("tempo must be between " + strconv.Itoa(MinBPM) + " and " + strconv.Itoa(MaxBPM) + " BPM")
	}
	s := &Song{BPM: bpm}
	lines := [NumChannels]string{lead, harmony, bass, drums}
	for ch := Channel(0); ch < NumChannels; ch++ {
		t, err := Parse(ch, lines[ch])
		if err != nil {
			return nil, err
		}
		s.Tracks[ch] = t
	}
	if err := s.Validate(); err != nil {
		return nil, err
	}
	return s, nil
}

// Validate checks the limits that apply to the song as a whole.
func (s *Song) Validate() error {
	if s.BPM < MinBPM || s.BPM > MaxBPM {
		return errors.New("tempo out of range")
	}
	if s.NoteCount() == 0 {
		return ErrEmpty
	}
	return nil
}

// Steps returns the length of the longest channel. Shorter channels are
// silent after they end; players loop the whole song.
func (s *Song) Steps() int {
	m := 0
	for _, t := range s.Tracks {
		if t.Steps > m {
			m = t.Steps
		}
	}
	return m
}

// Bars returns the length in bars, rounded up.
func (s *Song) Bars() int {
	return (s.Steps() + StepsPerBar - 1) / StepsPerBar
}

// DurationMs returns the play time of one pass in milliseconds.
// A step is a sixteenth note, so it lasts 60000 / BPM / 4 ms.
func (s *Song) DurationMs() int {
	return s.Steps() * 15000 / s.BPM
}

// NoteCount returns the number of sounding notes on all channels.
func (s *Song) NoteCount() int {
	n := 0
	for _, t := range s.Tracks {
		for _, note := range t.Notes {
			if !note.IsRest() {
				n++
			}
		}
	}
	return n
}

// Lines returns the canonical text of the four channels.
func (s *Song) Lines() [NumChannels]string {
	var out [NumChannels]string
	for i, t := range s.Tracks {
		out[i] = Format(t)
	}
	return out
}

// Transpose shifts the pitched channels by semi semitones. Drums stay put.
func (s *Song) Transpose(semi int) (*Song, error) {
	out := &Song{BPM: s.BPM}
	for i, t := range s.Tracks {
		tt, err := Transpose(t, semi)
		if err != nil {
			return nil, err
		}
		out.Tracks[i] = tt
	}
	return out, nil
}

// PitchSpan returns the lowest and highest pitch on the pitched channels, or
// ok == false when only drums play.
func (s *Song) PitchSpan() (lo, hi int, ok bool) {
	lo, hi = 128, -1
	for ch := Lead; ch <= Bass; ch++ {
		for _, n := range s.Tracks[ch].Notes {
			if n.IsRest() {
				continue
			}
			if n.Pitch < lo {
				lo = n.Pitch
			}
			if n.Pitch > hi {
				hi = n.Pitch
			}
		}
	}
	return lo, hi, hi >= 0
}
