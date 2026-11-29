package hearthstitch

import "strings"

// Canvas geometry and rules. They are constants on purpose: nobody, not even
// the deployer, can resize the cloth or change the pace after deployment.
const (
	Size            = 32 // the cloth is Size x Size stitches
	PaletteSize     = 16
	CooldownSeconds = 60    // one stitch per wallet per minute
	secondsPerDay   = 86400 // snapshots are cut on UTC day boundaries
	TopSize         = 10    // seats on the leaderboard
	hexDigits       = "0123456789abcdef"
)

// palette is a fixed 16-colour "hearth" palette. A stitch is stored as a
// single hex digit (4 bits of information), never as an RGB value.
var palette = [PaletteSize]string{
	"#1b1b22", // 0 soot (background)
	"#f4ede0", // 1 linen
	"#9aa0a6", // 2 ash
	"#5b5f66", // 3 iron
	"#7a4a2b", // 4 oak
	"#c98f52", // 5 honey
	"#e4572e", // 6 ember
	"#b3202a", // 7 wine
	"#f2b134", // 8 flame
	"#f7e08a", // 9 candle
	"#4f8a3c", // 10 moss
	"#a6d36f", // 11 hop
	"#2f6f8f", // 12 lake
	"#7cc4e0", // 13 frost
	"#6b4c9a", // 14 dusk
	"#e58fb1", // 15 rose
}

var paletteNames = [PaletteSize]string{
	"soot", "linen", "ash", "iron", "oak", "honey", "ember", "wine",
	"flame", "candle", "moss", "hop", "lake", "frost", "dusk", "rose",
}

// rows is the whole canvas: 32 strings of 32 hex digits. Placing a stitch
// rewrites exactly one 32-byte row, so a transaction never re-saves the cloth.
var rows []string

func init() {
	blank := strings.Repeat("0", Size)
	rows = make([]string, Size)
	for i := range rows {
		rows[i] = blank
	}
}

func colorAt(rs []string, x, y int) int {
	return hexVal(rs[y][x])
}

func hexVal(c byte) int {
	if c >= '0' && c <= '9' {
		return int(c - '0')
	}
	return int(c-'a') + 10
}

func setCell(x, y, color int) {
	r := rows[y]
	rows[y] = r[:x] + string(hexDigits[color]) + r[x+1:]
}

// pack flattens the cloth into one 1024-character string (a snapshot).
func pack() string {
	return strings.Join(rows, "")
}

// unpack is the inverse of pack.
func unpack(s string) []string {
	out := make([]string, Size)
	for i := 0; i < Size; i++ {
		out[i] = s[i*Size : (i+1)*Size]
	}
	return out
}

// census counts how many cells currently show each colour.
func census(rs []string) [PaletteSize]int {
	var n [PaletteSize]int
	for y := 0; y < Size; y++ {
		for x := 0; x < Size; x++ {
			n[hexVal(rs[y][x])]++
		}
	}
	return n
}
