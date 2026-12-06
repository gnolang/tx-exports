package chiptune

import "strings"

// ABC returns the song in ABC notation (https://abcnotation.com), the plain
// text sheet-music format understood by abcjs, EasyABC, MuseScore importers
// and many more. Each track becomes a voice; drums use MIDI channel 10.
func (s Song) ABC(title, composer string) string {
	var b strings.Builder
	b.WriteString("X:1\n")
	b.WriteString("T:" + abcText(title) + "\n")
	if composer != "" {
		b.WriteString("C:" + abcText(composer) + "\n")
	}
	b.WriteString("M:4/4\nL:1/16\n")
	b.WriteString("Q:1/4=" + itoa(s.Tempo) + "\n")
	b.WriteString("%%score (1 2 3 4)\n")
	b.WriteString("K:C\n") // pitches are written with explicit accidentals

	programs := [NumTracks]string{"80", "81", "38", ""}
	clefs := [NumTracks]string{"treble", "treble", "bass", "perc"}
	for t := 0; t < NumTracks; t++ {
		b.WriteString("V:" + itoa(t+1) + " name=\"" + TrackNames[t] + "\" clef=" + clefs[t] + "\n")
		if t == Drums {
			b.WriteString("%%MIDI channel 10\n")
		} else {
			b.WriteString("%%MIDI program " + programs[t] + "\n")
		}
		b.WriteString(abcVoice(s.MIDI(t)) + "\n")
	}
	return b.String()
}

// abcText strips characters that would break an ABC header line.
func abcText(s string) string {
	s = strings.ReplaceAll(s, "\n", " ")
	return strings.ReplaceAll(s, "%", "")
}

// abcVoice renders one track (as MIDI numbers with Rest/Sustain markers)
// bar by bar. Notes that cross a bar line are split and tied with "-".
func abcVoice(notes []int) string {
	var b strings.Builder
	for bar := 0; bar < Steps/StepsPerBar; bar++ {
		start := bar * StepsPerBar
		end := start + StepsPerBar
		sharped := map[string]bool{} // accidentals carry through a bar in ABC
		i := start
		for i < end {
			pitch, length := runAt(notes, i, end)
			if pitch == Rest {
				b.WriteString("z" + abcLen(length))
			} else {
				b.WriteString(abcPitch(pitch, sharped) + abcLen(length))
				// tie into the next bar if the note keeps sounding
				if i+length == end && end < Steps && notes[end] == Sustain {
					b.WriteString("-")
				}
			}
			i += length
		}
		b.WriteString(" |")
		if bar < Steps/StepsPerBar-1 {
			b.WriteString(" ")
		}
	}
	b.WriteString("]")
	return b.String()
}

// runAt returns the sounding pitch at step i (resolving sustains that started
// in an earlier bar) and how many steps it lasts before end.
func runAt(notes []int, i, end int) (pitch, length int) {
	pitch = notes[i]
	if pitch == Sustain {
		// a hold at the start of a bar continues the previous bar's note
		j := i
		for j > 0 && notes[j] == Sustain {
			j--
		}
		pitch = notes[j]
	}
	length = 1
	for i+length < end {
		n := notes[i+length]
		if pitch == Rest && n == Rest {
			length++
		} else if pitch != Rest && n == Sustain {
			length++
		} else {
			break
		}
	}
	return pitch, length
}

func abcLen(n int) string {
	if n == 1 {
		return ""
	}
	return itoa(n)
}

var abcLetters = []string{"C", "C", "D", "D", "E", "F", "F", "G", "G", "A", "A", "B"}
var abcIsSharp = []bool{false, true, false, true, false, false, true, false, true, false, true, false}

// abcPitch converts a MIDI number to an ABC pitch, writing an explicit
// natural when the same letter was sharpened earlier in the bar.
func abcPitch(midi int, sharped map[string]bool) string {
	pc := midi % 12
	octave := midi/12 - 1 // MIDI 60 = C4
	letter := abcLetters[pc]
	var name string
	switch {
	case octave >= 5:
		name = strings.ToLower(letter) + strings.Repeat("'", octave-5)
	default:
		name = letter + strings.Repeat(",", 4-octave)
	}
	acc := ""
	if abcIsSharp[pc] {
		acc = "^"
		sharped[name] = true
	} else if sharped[name] {
		acc = "="
		sharped[name] = false
	}
	return acc + name
}
