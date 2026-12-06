package chiptune

import (
	"strconv"
	"strings"
)

// JSON returns a self-contained document a player can render and play
// without knowing anything about scales:
//
//	{"tempo":120,"key":"D","scale":"dorian","steps":32,
//	 "tracks":[{"name":"Lead","pattern":"...","midi":[74,-2,-1,...]}, ...]}
//
// extra is a list of already-encoded `"field":value` pairs (for example
// metadata added by a realm) that is prepended to the object.
func (s Song) JSON(extra ...string) string {
	var b strings.Builder
	b.WriteString("{")
	for _, e := range extra {
		b.WriteString(e + ",")
	}
	b.WriteString(`"tempo":` + itoa(s.Tempo))
	b.WriteString(`,"key":` + Quote(KeyName(s.Key)))
	b.WriteString(`,"scale":` + Quote(s.Scale))
	b.WriteString(`,"steps":` + itoa(Steps))
	b.WriteString(`,"tracks":[`)
	for t := 0; t < NumTracks; t++ {
		if t > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"name":` + Quote(TrackNames[t]))
		b.WriteString(`,"pattern":` + Quote(s.Tracks[t]))
		b.WriteString(`,"midi":[`)
		for i, n := range s.MIDI(t) {
			if i > 0 {
				b.WriteString(",")
			}
			b.WriteString(itoa(n))
		}
		b.WriteString("]}")
	}
	b.WriteString("]}")
	return b.String()
}

// Quote returns s as a JSON string literal.
func Quote(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for _, r := range s {
		switch {
		case r == '"':
			b.WriteString(`\"`)
		case r == '\\':
			b.WriteString(`\\`)
		case r < 0x20:
			h := strconv.FormatInt(int64(r), 16)
			b.WriteString(`\u` + strings.Repeat("0", 4-len(h)) + h)
		default:
			b.WriteRune(r)
		}
	}
	b.WriteByte('"')
	return b.String()
}
