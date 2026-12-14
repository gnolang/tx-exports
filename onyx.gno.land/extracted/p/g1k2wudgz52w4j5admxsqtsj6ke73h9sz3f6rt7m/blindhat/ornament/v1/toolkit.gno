package ornament

import (
	"crypto/sha256"
	"encoding/binary"
	"strconv"
	"strings"
	"unicode/utf8"
)

// Charms are drawn in this order, whatever order the input lists them in.
var charmOrder = []string{"detective", "ghost", "host"}

// Fact is one fact from the owner's record, for a design that shows it.
type Fact struct {
	Key   string
	Value int
}

// FactKeys are the facts the realm gives a design, in this order. Most are
// live: they are read from the owner's record each time the ornament is drawn.
var FactKeys = []string{"kept", "hosted", "finished", "watchdog", "spark", "detective", "group", "year", "since"}

// Theme is a theme a host can pick: a key the realm stores and a name for people.
type Theme struct {
	Key  string
	Name string
}

// Input is everything an ornament is drawn from.
type Input struct {
	Seed      []byte   // 32 bytes: the ornament's own seed
	RoundSeed []byte   // 32 bytes: picks the palette family the round shares
	Name      string   // the member's profile name when the token was minted
	Occasion  string   // the occasion key, such as "secret-santa"; empty for awards
	Design    string   // the design id, such as "secret-santa-2026"
	Theme     string   // the host's theme key; empty or unknown means the round seed picks
	Award     string   // the award key, for award tokens; empty for keepsakes
	Title     string   // the round's title, or the award's label
	Charms    []string // badge charms: "detective", "ghost", "host"
	Facts     []Fact   // facts from the owner's record
	Bare      bool     // leave out the card background
}

// FactOf is the value of a fact, or 0 when the input does not have it.
func (in Input) FactOf(key string) int {
	for _, f := range in.Facts {
		if f.Key == key {
			return f.Value
		}
	}
	return 0
}

// Attribute is one metadata attribute, as GRC721 metadata lists them.
type Attribute struct {
	Key   string
	Value string
}

// Rand gives seeded bytes: block i is SHA-256(label ‖ 0x00 ‖ seed ‖ u32 i), read in order.
type Rand struct {
	prefix  []byte
	counter uint32
	buf     [32]byte
	i       int
}

// NewRand starts the byte stream for a label and seed.
func NewRand(label string, seed []byte) *Rand {
	prefix := make([]byte, 0, len(label)+1+len(seed))
	prefix = append(prefix, label...)
	prefix = append(prefix, 0)
	prefix = append(prefix, seed...)
	r := &Rand{prefix: prefix}
	r.refill()
	return r
}

func (r *Rand) refill() {
	m := make([]byte, len(r.prefix)+4)
	copy(m, r.prefix)
	binary.BigEndian.PutUint32(m[len(r.prefix):], r.counter)
	r.buf = sha256.Sum256(m)
	r.i = 0
}

// Byte returns the next byte.
func (r *Rand) Byte() int {
	if r.i == 32 {
		r.counter++
		r.refill()
	}
	b := r.buf[r.i]
	r.i++
	return int(b)
}

// U16 returns the next two bytes as a big-endian number.
func (r *Rand) U16() int {
	hi := r.Byte()
	return hi*256 + r.Byte()
}

// Int returns a number below n. The bias is under n/65536, fine for art.
func (r *Rand) Int(n int) int {
	return r.U16() % n
}

// Angles from the top, clockwise, times 1000: twenty steps of 18 degrees, twelve of 30.
var (
	C20 = []int{0, 309, 588, 809, 951, 1000, 951, 809, 588, 309, 0, -309, -588, -809, -951, -1000, -951, -809, -588, -309}
	S20 = []int{-1000, -951, -809, -588, -309, 0, 309, 588, 809, 951, 1000, 951, 809, 588, 309, 0, -309, -588, -809, -951}
	C12 = []int{0, 500, 866, 1000, 866, 500, 0, -500, -866, -1000, -866, -500}
	S12 = []int{-1000, -866, -500, 0, 500, 866, 1000, 866, 500, 0, -500, -866}
)

// Itoa prints an integer in base 10.
func Itoa(n int) string { return strconv.Itoa(n) }

// EscapeXML escapes text for SVG content and attribute values.
func EscapeXML(s string) string {
	out := make([]byte, 0, len(s))
	for i := 0; i < len(s); i++ {
		switch s[i] {
		case '&':
			out = append(out, "&amp;"...)
		case '<':
			out = append(out, "&lt;"...)
		case '>':
			out = append(out, "&gt;"...)
		case '"':
			out = append(out, "&quot;"...)
		default:
			out = append(out, s[i])
		}
	}
	return string(out)
}

// Initials takes the first character of each of the first two words, split on
// spaces. Characters are Unicode code points; only a–z are uppercased.
func Initials(name string) string {
	out := ""
	words := 0
	start := -1
	for i := 0; i <= len(name); i++ {
		if i < len(name) && name[i] != ' ' {
			if start < 0 {
				start = i
			}
			continue
		}
		if start < 0 {
			continue
		}
		first := []rune(name[start:i])[0]
		if first >= 'a' && first <= 'z' {
			first -= 'a' - 'A'
		}
		out += string(first)
		start = -1
		words++
		if words == 2 {
			break
		}
	}
	return out
}

// HexPrefix is the hex of the first n bytes.
func HexPrefix(b []byte, n int) string {
	const digits = "0123456789abcdef"
	out := make([]byte, 2*n)
	for i := 0; i < n; i++ {
		out[2*i] = digits[b[i]>>4]
		out[2*i+1] = digits[b[i]&15]
	}
	return string(out)
}

// CharmsInOrder returns the known charms in the input, once each, in the fixed order.
func CharmsInOrder(charms []string) []string {
	var out []string
	for _, c := range charmOrder {
		for _, d := range charms {
			if c == d {
				out = append(out, c)
				break
			}
		}
	}
	return out
}

// glyphs is a stroke alphabet on a 4 x 6 grid, so letters look the same
// everywhere, with no fonts: lines of grid points, "x,y x,y|x,y …".
var glyphs = map[rune]string{
	'A': "0,6 0,2 2,0 4,2 4,6|0,4 4,4",
	'B': "0,3 0,0 3,0 4,1 4,2 3,3 0,3 0,6 3,6 4,5 4,4 3,3",
	'C': "4,1 3,0 1,0 0,1 0,5 1,6 3,6 4,5",
	'D': "0,0 0,6 2,6 4,4 4,2 2,0 0,0",
	'E': "4,0 0,0 0,6 4,6|0,3 3,3",
	'F': "4,0 0,0 0,6|0,3 3,3",
	'G': "4,1 3,0 1,0 0,1 0,5 1,6 3,6 4,5 4,3 2,3",
	'H': "0,0 0,6|4,0 4,6|0,3 4,3",
	'I': "1,0 3,0|2,0 2,6|1,6 3,6",
	'J': "4,0 4,5 3,6 1,6 0,5",
	'K': "0,0 0,6|4,0 0,4|1,3 4,6",
	'L': "0,0 0,6 4,6",
	'M': "0,6 0,0 2,3 4,0 4,6",
	'N': "0,6 0,0 4,6 4,0",
	'O': "1,0 3,0 4,1 4,5 3,6 1,6 0,5 0,1 1,0",
	'P': "0,6 0,0 3,0 4,1 4,2 3,3 0,3",
	'Q': "1,0 3,0 4,1 4,5 3,6 1,6 0,5 0,1 1,0|2,4 4,6",
	'R': "0,6 0,0 3,0 4,1 4,2 3,3 0,3|2,3 4,6",
	'S': "4,1 3,0 1,0 0,1 0,2 1,3 3,3 4,4 4,5 3,6 1,6 0,5",
	'T': "0,0 4,0|2,0 2,6",
	'U': "0,0 0,5 1,6 3,6 4,5 4,0",
	'V': "0,0 2,6 4,0",
	'W': "0,0 1,6 2,3 3,6 4,0",
	'X': "0,0 4,6|4,0 0,6",
	'Y': "0,0 2,3 4,0|2,3 2,6",
	'Z': "0,0 4,0 0,6 4,6",
	'0': "1,0 3,0 4,1 4,5 3,6 1,6 0,5 0,1 1,0|1,5 3,1",
	'1': "1,1 2,0 2,6|1,6 3,6",
	'2': "0,1 1,0 3,0 4,1 4,2 0,6 4,6",
	'3': "0,1 1,0 3,0 4,1 4,2 3,3 4,4 4,5 3,6 1,6 0,5|1,3 3,3",
	'4': "3,6 3,0 0,4 4,4",
	'5': "4,0 0,0 0,3 3,3 4,4 4,5 3,6 0,6",
	'6': "4,1 3,0 1,0 0,1 0,5 1,6 3,6 4,5 4,4 3,3 0,3",
	'7': "0,0 4,0 1,6",
	'8': "1,3 0,2 0,1 1,0 3,0 4,1 4,2 3,3 1,3 0,4 0,5 1,6 3,6 4,5 4,4 3,3",
	'9': "4,3 1,3 0,2 0,1 1,0 3,0 4,1 4,5 3,6 1,6 0,5",
	'-': "1,3 3,3",
	'+': "0,3 4,3|2,1 2,5",
	'.': "2,5 2,6",
	'\'': "2,0 2,2",
	'&': "4,6 1,2 1,1 2,0 3,1 3,2 0,4 0,5 1,6 2,6 4,4",
}

// marks stand in for characters the alphabet does not have, chosen by the code point.
var marks = []string{"2,0 4,3 2,6 0,3 2,0|2,2 2,4", "0,3 4,3|2,1 2,5|1,2 3,4|3,2 1,4", "1,0 3,0 4,2 3,6 1,6 0,2 1,0"}

// baseOf lists common accented Latin letters, each group after its base letter.
const baseOf = "AÀÁÂÄÃÅàáâäãå CÇç EÈÉÊËèéêëƐɛ IÌÍÎÏìíîï NÑñŊŋ OÒÓÔÖÕØòóôöõøƆɔ UÙÚÛÜùúûü YÝýÿ"

var base = map[rune]rune{}

func init() {
	for _, group := range strings.Split(baseOf, " ") {
		var b rune
		for i, c := range group {
			if i == 0 {
				b = c
				continue
			}
			base[c] = b
		}
	}
}

// GlyphOf is the strokes of one character.
func GlyphOf(ch rune) string {
	up := ch
	if ch >= 'a' && ch <= 'z' {
		up = ch - ('a' - 'A')
	}
	if g, ok := glyphs[up]; ok {
		return g
	}
	if b, ok := base[up]; ok {
		return glyphs[b]
	}
	return marks[int(ch)%len(marks)]
}

// TextPath is path data for text in the stroke alphabet: letters 4s wide and
// 6s tall, 2s apart, top left at (x, y).
func TextPath(text string, x, y, s int) string {
	var b strings.Builder
	cx := x
	for _, ch := range text {
		if ch != ' ' {
			for _, line := range strings.Split(GlyphOf(ch), "|") {
				for i, p := range strings.Split(line, " ") {
					if i == 0 {
						b.WriteByte('M')
					} else {
						b.WriteByte('L')
					}
					b.WriteString(strconv.Itoa(cx + int(p[0]-'0')*s))
					b.WriteByte(' ')
					b.WriteString(strconv.Itoa(y + int(p[2]-'0')*s))
				}
			}
		}
		cx += 6 * s
	}
	return b.String()
}

// TextWidth is the width of text in the stroke alphabet at scale s.
func TextWidth(text string, s int) int {
	return utf8.RuneCountInString(text)*6*s - 2*s
}

// StrokeText is text in the stroke alphabet, centred on cx, its top at y.
func StrokeText(text string, cx, y, s int, color, width, extra string) string {
	return `<path d="` + TextPath(text, cx-TextWidth(text, s)/2, y, s) + `" stroke="` + color + `" stroke-width="` + width + `" stroke-linecap="round" stroke-linejoin="round" fill="none"` + extra + `/>`
}

// Dot is a circle.
func Dot(x, y, r int, fill, extra string) string {
	return `<circle cx="` + Itoa(x) + `" cy="` + Itoa(y) + `" r="` + Itoa(r) + `" fill="` + fill + `"` + extra + `/>`
}

// Rot is a rotate attribute, or nothing for 0 degrees.
func Rot(a, cx, cy int) string {
	if a == 0 {
		return ""
	}
	return ` transform="rotate(` + Itoa(a) + ` ` + Itoa(cx) + ` ` + Itoa(cy) + `)"`
}

// Pt is the point at radius r and step j of twenty around (cx, cy), from the
// top, clockwise.
func Pt(cx, cy, r, j int) (int, int) {
	return cx + C20[j%20]*r/1000, cy + S20[j%20]*r/1000
}

// StarPath is a five-pointed star's path data.
func StarPath(cx, cy, ro, ri int) string {
	d := ""
	for k := 0; k < 10; k++ {
		r := ri
		if k%2 == 0 {
			r = ro
		}
		if k == 0 {
			d += "M"
		} else {
			d += "L"
		}
		d += Itoa(cx+C20[k*2]*r/1000) + " " + Itoa(cy+S20[k*2]*r/1000)
	}
	return d + "Z"
}

// CurvedBand is a band across a 240-wide card that bends like a latitude on a
// sphere seen from a little above.
func CurvedBand(y, h, bulge int, fill, extra string) string {
	return `<path d="M0 ` + Itoa(y) + `Q120 ` + Itoa(y+2*bulge) + ` 240 ` + Itoa(y) + `L240 ` + Itoa(y+h) + `Q120 ` + Itoa(y+h+2*bulge) + ` 0 ` + Itoa(y+h) + `Z" fill="` + fill + `"` + extra + `/>`
}
