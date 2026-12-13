// Package puzzle generates a floor from a public seed and a floor key.
//
// seed_f = SHA-256(salt ‖ runID ‖ floor), both integers as 8-byte big-endian.
// The code word is chosen from SHA-256(seed_f ‖ k_f). The switch order is a
// permutation of 1..n from SHA-256(seed_f ‖ word), and it is only meaningful
// once the word is known, which is at the code solve.
// A chain link holds when SHA-256(revealed) equals the hash the realm already stores.
//
// The byte layout is the contract shared with the player app's port, frontend/src/lantern/generate.ts,
// held to fixtures.json by both test suites.
package puzzle

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/tier/v1"
)

// GeneratorVersion is mixed into PuzzleVersion. Raise it when the picker changes.
const GeneratorVersion = 1

var paletteName = []string{
	"violet", "amber", "copper", "white", "teal", "rose",
	"indigo", "gold", "sage", "slate", "coral", "ivory",
}

var paletteHex = []string{
	"#8b5cf6", "#ffbf00", "#b87333", "#f5f1e8", "#0f766e", "#e11d48",
	"#4338ca", "#a16207", "#4d7c0f", "#475569", "#f97316", "#e7e5e4",
}

// Code is one floor's word, the colour sequence, and the legend.
type Code struct {
	Word     string
	Sequence []string
	Letters  []string
	Colors   []string
}

// PaletteSize is the number of named colours. A word may not need more distinct letters.
func PaletteSize() int { return len(paletteName) }

// WordCount is how many curated words have this length.
func WordCount(length int) int {
	switch length {
	case 4:
		return words4
	case 5:
		return words5
	case 6:
		return words6
	case 7:
		return words7
	case 8:
		return words8
	default:
		return 0
	}
}

// WordAt returns the index-th word of a length. The index is zero-based.
func WordAt(length, index int) string {
	count := WordCount(length)
	if count == 0 || index < 0 || index >= count {
		panic("Word index is outside the list.")
	}
	start := lengthStart(length) + index*length
	return wordBlob[start : start+length]
}

func lengthStart(length int) int {
	switch length {
	case 4:
		return 0
	case 5:
		return words4 * 4
	case 6:
		return words4*4 + words5*5
	case 7:
		return words4*4 + words5*5 + words6*6
	case 8:
		return words4*4 + words5*5 + words6*6 + words7*7
	default:
		return 0
	}
}

// Seed is SHA-256(salt ‖ runID ‖ floor) for a positive run and floor.
func Seed(salt []byte, runID int64, floor int) []byte {
	if runID < 1 || floor < 1 {
		panic("Run and floor must be positive.")
	}
	buf := make([]byte, 0, len(salt)+16)
	buf = append(buf, salt...)
	buf = appendInt64(buf, runID)
	buf = appendInt64(buf, int64(floor))
	return digest(buf)
}

// OpenKey is the public floor key for a run whose split is off.
func OpenKey() []byte {
	return digest([]byte("relay-worlds/open/v1"))
}

// Linked reports whether revealed hashes to the value the realm already holds.
func Linked(held, revealed []byte) bool {
	if len(held) != sha256.Size || len(revealed) == 0 {
		return false
	}
	return bytes.Equal(digest(revealed), held)
}

// Next is SHA-256(revealed), the chain head after a floor key is shown.
func Next(revealed []byte) []byte {
	return digest(revealed)
}

// GenerateCode builds the code room for a floor from the seed, the floor key, and the tier.
func GenerateCode(seed, key []byte, tierID string, floor int) Code {
	length := tier.Letters(tierID, floor)
	material := digest(append(append([]byte{}, seed...), key...))
	count := WordCount(length)
	if count == 0 {
		panic("No words of that length.")
	}
	word := WordAt(length, beUint32(material[:4])%count)
	letters := distinct(word)
	colors := assign(letters, material)
	sequence := make([]string, len(word))
	for i := 0; i < len(word); i++ {
		sequence[i] = colors[indexByte(letters, word[i])]
	}
	shown := make([]string, len(letters))
	for i := range letters {
		shown[i] = string(letters[i : i+1])
	}
	return Code{Word: word, Sequence: sequence, Letters: shown, Colors: colors}
}

// GenerateOrder is the switch permutation created from the seed and the solved word.
func GenerateOrder(seed []byte, word string, count int) []int {
	if count < 1 {
		panic("A floor needs at least one switch.")
	}
	stream := digest(append(append([]byte{}, seed...), []byte(word)...))
	items := make([]int, count)
	for i := range items {
		items[i] = i + 1
	}
	off := 0
	for i := count - 1; i > 0; i-- {
		var draw int
		draw, off, stream = take(stream, off)
		swap := draw % (i + 1)
		items[i], items[swap] = items[swap], items[i]
	}
	return items
}

// GenerateOrderFor uses the tier's switch count for the floor.
func GenerateOrderFor(seed []byte, word, tierID string, floor int) []int {
	return GenerateOrder(seed, word, tier.Switches(tierID, floor))
}

// DescribeCode is the fixture form: WORD|colours|L:colour,E:colour.
func DescribeCode(p Code) string {
	return p.Word + "|" + strings.Join(p.Sequence, ",") + "|" + joinPairs(p.Letters, p.Colors)
}

// DescribeOrder is the fixture form: "2 4 1 3".
func DescribeOrder(order []int) string {
	parts := make([]string, len(order))
	for i, n := range order {
		parts[i] = strconv.Itoa(n)
	}
	return strings.Join(parts, " ")
}

// PuzzleVersion is the hex SHA-256 of the generator version, the word list, and the palette.
func PuzzleVersion() string {
	var b strings.Builder
	b.WriteString("relay-worlds/puzzle/v1\n")
	b.WriteString(strconv.Itoa(GeneratorVersion))
	b.WriteByte('\n')
	b.WriteString(wordBlob)
	b.WriteByte('\n')
	for i := range paletteName {
		b.WriteString(paletteName[i])
		b.WriteByte(' ')
		b.WriteString(paletteHex[i])
		b.WriteByte('\n')
	}
	return hex.EncodeToString(digest([]byte(b.String())))
}

func assign(letters []byte, material []byte) []string {
	stream := digest(append(append([]byte{}, material...), []byte("palette")...))
	idx := make([]int, len(paletteName))
	for i := range idx {
		idx[i] = i
	}
	off := 0
	for i := len(idx) - 1; i > 0; i-- {
		var draw int
		draw, off, stream = take(stream, off)
		swap := draw % (i + 1)
		idx[i], idx[swap] = idx[swap], idx[i]
	}
	colors := make([]string, len(letters))
	for i := range letters {
		colors[i] = paletteName[idx[i]]
	}
	return colors
}

func take(stream []byte, off int) (int, int, []byte) {
	if off+4 > len(stream) {
		stream = digest(stream)
		off = 0
	}
	draw := int(stream[off])<<24 | int(stream[off+1])<<16 | int(stream[off+2])<<8 | int(stream[off+3])
	return draw, off + 4, stream
}

func beUint32(b []byte) int {
	return int(b[0])<<24 | int(b[1])<<16 | int(b[2])<<8 | int(b[3])
}

func distinct(word string) []byte {
	var out []byte
	for i := 0; i < len(word); i++ {
		if indexByte(out, word[i]) < 0 {
			out = append(out, word[i])
		}
	}
	return out
}

func indexByte(b []byte, c byte) int {
	for i := 0; i < len(b); i++ {
		if b[i] == c {
			return i
		}
	}
	return -1
}

func joinPairs(letters, colors []string) string {
	parts := make([]string, len(letters))
	for i := range letters {
		parts[i] = letters[i] + ":" + colors[i]
	}
	return strings.Join(parts, ",")
}

func appendInt64(dst []byte, n int64) []byte {
	return append(dst,
		byte(n>>56), byte(n>>48), byte(n>>40), byte(n>>32),
		byte(n>>24), byte(n>>16), byte(n>>8), byte(n),
	)
}

func digest(data []byte) []byte {
	sum := sha256.Sum256(data)
	out := make([]byte, sha256.Size)
	copy(out, sum[:])
	return out
}
