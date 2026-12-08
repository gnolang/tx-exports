package tune

import (
	"strconv"
	"strings"
)

// JSON returns the tune as a JSON object, with the loop length in ms.
func (t Tune) JSON() string {
	var b strings.Builder
	b.WriteString(`{"bpm":`)
	b.WriteString(strconv.Itoa(t.BPM))
	b.WriteString(`,"key":`)
	b.WriteString(Quote(KeyName(t.Key)))
	b.WriteString(`,"keyIndex":`)
	b.WriteString(strconv.Itoa(t.Key))
	b.WriteString(`,"scale":`)
	b.WriteString(Quote(t.Scale))
	for i, tr := range t.tracks() {
		b.WriteString(`,"`)
		b.WriteString(Tracks[i])
		b.WriteString(`":`)
		b.WriteString(Quote(tr))
	}
	b.WriteString(`,"loopMs":`)
	b.WriteString(strconv.FormatInt(t.LoopMs(), 10))
	b.WriteString(`,"text":`)
	b.WriteString(Quote(t.String()))
	b.WriteString(`}`)
	return b.String()
}

// Quote returns s as a JSON string literal. Control characters are escaped;
// other UTF-8 passes through unchanged, which JSON allows.
func Quote(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch {
		case c == '"':
			b.WriteString(`\"`)
		case c == '\\':
			b.WriteString(`\\`)
		case c == '\n':
			b.WriteString(`\n`)
		case c == '\r':
			b.WriteString(`\r`)
		case c == '\t':
			b.WriteString(`\t`)
		case c < 0x20 || c == 0x7f:
			b.WriteString(`\u00`)
			b.WriteByte(hexDigit(c >> 4))
			b.WriteByte(hexDigit(c & 0xf))
		case c == '<' || c == '>' || c == '&':
			// Keep the JSON safe to drop into HTML.
			b.WriteString(`\u00`)
			b.WriteByte(hexDigit(c >> 4))
			b.WriteByte(hexDigit(c & 0xf))
		default:
			b.WriteByte(c)
		}
	}
	b.WriteByte('"')
	return b.String()
}

func hexDigit(v byte) byte {
	if v < 10 {
		return '0' + v
	}
	return 'a' + v - 10
}
