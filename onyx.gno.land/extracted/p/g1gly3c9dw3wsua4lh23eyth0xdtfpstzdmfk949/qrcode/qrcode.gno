// Package qrcode encodes text as a QR Code (ISO/IEC 18004, model 2) and
// renders it as SVG, entirely in Gno.
//
// It needs no off-chain service: a realm can put a scannable QR Code into
// its Render output, and gnoweb shows it as an image.
//
//	code, err := qrcode.Encode("https://gno.land", qrcode.Medium)
//	if err != nil {
//		panic(err)
//	}
//	return code.Markdown("scan me")
//
// The encoder uses byte mode, versions 1 to 40 and all four error
// correction levels. It picks the smallest version that fits and, unless a
// mask is forced with EncodeWithMask, the mask with the lowest penalty
// score. The structure follows Project Nayuki's QR Code generator (MIT
// License), rewritten for Gno.
package qrcode

import (
	"errors"
	"strconv"
	"strings"
)

// Ecc is an error correction level. A higher level survives more damage
// but stores less data.
type Ecc int

const (
	Low      Ecc = iota // recovers about 7% of the symbol
	Medium              // about 15%
	Quartile            // about 25%
	High                // about 30%
)

// AutoMask lets Encode choose the mask with the lowest penalty score.
const AutoMask = -1

const (
	MinVersion = 1
	MaxVersion = 40
)

var (
	ErrTooLong     = errors.New("qrcode: data too long for a QR Code")
	ErrInvalidEcc  = errors.New("qrcode: invalid error correction level")
	ErrInvalidMask = errors.New("qrcode: mask must be -1 (auto) or 0..7")
)

// String returns the level's one-letter name: L, M, Q or H.
func (e Ecc) String() string {
	switch e {
	case Low:
		return "L"
	case Medium:
		return "M"
	case Quartile:
		return "Q"
	case High:
		return "H"
	}
	return "?"
}

// formatBits is the 2-bit value the format information stores for e.
func (e Ecc) formatBits() int {
	switch e {
	case Low:
		return 1
	case Medium:
		return 0
	case Quartile:
		return 3
	}
	return 2 // High
}

// Code is an encoded QR Code symbol: a square grid of dark and light modules.
type Code struct {
	version int
	size    int
	ecc     Ecc
	mask    int
	modules []bool // row-major, true is dark
}

// Encode returns the smallest QR Code that holds text as bytes at level ecc.
func Encode(text string, ecc Ecc) (*Code, error) {
	return EncodeWithMask(text, ecc, AutoMask)
}

// EncodeWithMask is Encode with a fixed mask pattern (0..7). Choosing the
// mask yourself skips the penalty scoring, which roughly divides the work
// by eight; any mask gives a valid code.
func EncodeWithMask(text string, ecc Ecc, mask int) (*Code, error) {
	if ecc < Low || ecc > High {
		return nil, ErrInvalidEcc
	}
	if mask < AutoMask || mask > 7 {
		return nil, ErrInvalidMask
	}
	data := []byte(text)
	version := 0
	for v := MinVersion; v <= MaxVersion; v++ {
		if 4+countBits(v)+len(data)*8 <= numDataCodewords(v, ecc)*8 {
			version = v
			break
		}
	}
	if version == 0 {
		return nil, ErrTooLong
	}

	codewords := addEcc(encodeData(data, version, ecc), version, ecc)

	size := version*4 + 17
	q := &Code{version: version, size: size, ecc: ecc, mask: mask, modules: make([]bool, size*size)}
	isFunction := make([]bool, size*size)
	q.drawFunctionPatterns(isFunction)
	q.drawCodewords(codewords, isFunction)

	if mask == AutoMask {
		best, minPenalty := 0, -1
		for m := 0; m < 8; m++ {
			q.applyMask(m, isFunction)
			q.drawFormatBits(m, isFunction)
			p := q.penalty()
			if minPenalty < 0 || p < minPenalty {
				best, minPenalty = m, p
			}
			q.applyMask(m, isFunction) // XOR again to undo
		}
		mask = best
	}
	q.mask = mask
	q.applyMask(mask, isFunction)
	q.drawFormatBits(mask, isFunction)
	return q, nil
}

// MustEncode is Encode that panics on error.
func MustEncode(text string, ecc Ecc) *Code {
	q, err := Encode(text, ecc)
	if err != nil {
		panic(err.Error())
	}
	return q
}

// Version returns the symbol version, 1 to 40.
func (q *Code) Version() int { return q.version }

// Size returns the width of the symbol in modules, without quiet zone.
func (q *Code) Size() int { return q.size }

// Ecc returns the error correction level.
func (q *Code) Ecc() Ecc { return q.ecc }

// Mask returns the mask pattern used, 0 to 7.
func (q *Code) Mask() int { return q.mask }

// Module reports whether the module at column x, row y is dark. Coordinates
// outside the symbol are light.
func (q *Code) Module(x, y int) bool {
	if x < 0 || y < 0 || x >= q.size || y >= q.size {
		return false
	}
	return q.modules[y*q.size+x]
}

// String draws the symbol as text, one row per line, '#' for dark and '.'
// for light, without quiet zone.
func (q *Code) String() string {
	var b strings.Builder
	for y := 0; y < q.size; y++ {
		for x := 0; x < q.size; x++ {
			if q.modules[y*q.size+x] {
				b.WriteByte('#')
			} else {
				b.WriteByte('.')
			}
		}
		b.WriteByte('\n')
	}
	return b.String()
}

// SVG renders the symbol as a standalone SVG image. border is the quiet
// zone in modules (the standard asks for 4) and moduleSize the width of one
// module in pixels. Each row of dark modules is one stroked path segment
// per run, which keeps the output to a few bytes per run.
func (q *Code) SVG(border, moduleSize int, dark, light string) string {
	return string(q.appendSVG(nil, border, moduleSize, attr(dark, "#000000"), attr(light, "#ffffff")))
}

// DataURI returns the SVG (4-module quiet zone, black on white) as a
// base64 data URI, the form gnoweb accepts as an image source.
func (q *Code) DataURI(moduleSize int) string {
	svg := q.appendSVG(nil, 4, moduleSize, "#000000", "#ffffff")
	return string(appendBase64([]byte("data:image/svg+xml;base64,"), svg))
}

// Markdown returns a markdown image of the symbol, which gnoweb renders.
// alt is used as written: callers must sanitize untrusted text.
func (q *Code) Markdown(alt string) string {
	return "![" + alt + "](" + q.DataURI(8) + ")"
}

func (q *Code) appendSVG(buf []byte, border, moduleSize int, dark, light string) []byte {
	if border < 0 {
		border = 0
	}
	if moduleSize < 1 {
		moduleSize = 1
	}
	dim := strconv.Itoa(q.size + border*2)
	px := strconv.Itoa((q.size + border*2) * moduleSize)
	buf = append(buf, `<svg xmlns="http://www.w3.org/2000/svg" width="`+px+`" height="`+px+
		`" viewBox="0 0 `+dim+" "+dim+`" shape-rendering="crispEdges"><rect width="100%" height="100%" fill="`+light+
		`"/><path stroke="`+dark+`" d="`...)
	for y := 0; y < q.size; y++ {
		row := q.modules[y*q.size : (y+1)*q.size]
		pen := -1 // x where the pen is on this row, -1 before the first run
		x := 0
		for x < q.size {
			if !row[x] {
				x++
				continue
			}
			start := x
			for x < q.size && row[x] {
				x++
			}
			if pen < 0 {
				// absolute move to the run's left edge, at the middle of the row
				buf = append(buf, 'M')
				buf = append(buf, smallInt(start+border)...)
				buf = append(buf, ' ')
				buf = append(buf, smallInt(y+border)...)
				buf = append(buf, ".5h"...)
			} else {
				buf = append(buf, 'm')
				buf = append(buf, smallInt(start-pen)...)
				buf = append(buf, " 0h"...)
			}
			buf = append(buf, smallInt(x-start)...)
			pen = x
		}
	}
	return append(buf, `"/></svg>`...)
}

// smallInt formats non-negative coordinates (at most 177 + 2*border).
func smallInt(n int) string {
	if n >= 0 && n < len(digits) {
		return digits[n]
	}
	return strconv.Itoa(n)
}

var digits [256]string

func init() {
	for i := range digits {
		digits[i] = strconv.Itoa(i)
	}
}

const b64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

// appendBase64 is standard base64 with padding, written out for the VM:
// it is several times cheaper in gas than encoding/base64.
func appendBase64(dst, src []byte) []byte {
	n := len(src)
	i := 0
	for ; i+3 <= n; i += 3 {
		v := int(src[i])<<16 | int(src[i+1])<<8 | int(src[i+2])
		dst = append(dst, b64[v>>18], b64[v>>12&63], b64[v>>6&63], b64[v&63])
	}
	switch n - i {
	case 1:
		v := int(src[i]) << 16
		dst = append(dst, b64[v>>18], b64[v>>12&63], '=', '=')
	case 2:
		v := int(src[i])<<16 | int(src[i+1])<<8
		dst = append(dst, b64[v>>18], b64[v>>12&63], b64[v>>6&63], '=')
	}
	return dst
}

// attr keeps an SVG colour attribute to a safe character set.
func attr(s, fallback string) string {
	if s == "" || len(s) > 32 {
		return fallback
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		ok := c == '#' || c == '(' || c == ')' || c == ',' || c == '.' || c == ' ' || c == '%' ||
			(c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
		if !ok {
			return fallback
		}
	}
	return s
}

// ---- data and error correction ----

// countBits is the width of the byte-mode character count field.
func countBits(version int) int {
	if version <= 9 {
		return 8
	}
	return 16
}

// encodeData builds the data codewords: mode, count, bytes, terminator, padding.
func encodeData(data []byte, version int, ecc Ecc) []byte {
	capacity := numDataCodewords(version, ecc) * 8
	var bb bitBuffer
	bb.append(4, 4) // byte mode indicator 0100
	bb.append(len(data), countBits(version))
	for _, c := range data {
		bb.append(int(c), 8)
	}
	term := capacity - bb.n
	if term > 4 {
		term = 4
	}
	bb.append(0, term)
	bb.append(0, (8-bb.n%8)%8)
	for pad := 0xEC; bb.n < capacity; pad ^= 0xEC ^ 0x11 {
		bb.append(pad, 8)
	}
	return bb.bytes
}

// bitBuffer appends bits most significant first.
type bitBuffer struct {
	bytes []byte
	n     int
}

func (bb *bitBuffer) append(val, length int) {
	for i := length - 1; i >= 0; i-- {
		if bb.n%8 == 0 {
			bb.bytes = append(bb.bytes, 0)
		}
		if (val>>uint(i))&1 != 0 {
			bb.bytes[bb.n/8] |= byte(0x80 >> uint(bb.n%8))
		}
		bb.n++
	}
}

// addEcc splits data into blocks, appends Reed-Solomon codewords to each
// and interleaves the result.
func addEcc(data []byte, version int, ecc Ecc) []byte {
	numBlocks := numEccBlocks[ecc][version]
	blockEccLen := eccCodewordsPerBlock[ecc][version]
	rawCodewords := numRawDataModules(version) / 8
	numShortBlocks := numBlocks - rawCodewords%numBlocks
	shortBlockLen := rawCodewords / numBlocks

	divisor := rsDivisor(blockEccLen)
	blocks := make([][]byte, numBlocks)
	k := 0
	for i := 0; i < numBlocks; i++ {
		datLen := shortBlockLen - blockEccLen
		if i >= numShortBlocks {
			datLen++
		}
		dat := data[k : k+datLen]
		k += datLen
		block := make([]byte, 0, shortBlockLen+1)
		block = append(block, dat...)
		if i < numShortBlocks {
			block = append(block, 0) // placeholder, skipped when interleaving
		}
		block = append(block, rsRemainder(dat, divisor)...)
		blocks[i] = block
	}

	result := make([]byte, 0, rawCodewords)
	for i := 0; i < len(blocks[0]); i++ {
		for j := 0; j < numBlocks; j++ {
			if i != shortBlockLen-blockEccLen || j >= numShortBlocks {
				result = append(result, blocks[j][i])
			}
		}
	}
	return result
}

// rsDivisor returns the generator polynomial of the given degree, highest
// term first, leading 1 omitted.
func rsDivisor(degree int) []byte {
	result := make([]byte, degree)
	result[degree-1] = 1
	root := byte(1)
	for i := 0; i < degree; i++ {
		for j := 0; j < degree; j++ {
			result[j] = gfMul(result[j], root)
			if j+1 < degree {
				result[j] ^= result[j+1]
			}
		}
		root = gfMul(root, 0x02)
	}
	return result
}

// rsRemainder returns the Reed-Solomon error correction codewords of data.
func rsRemainder(data, divisor []byte) []byte {
	n := len(divisor)
	logDiv := make([]int, n)
	for i, d := range divisor {
		logDiv[i] = -1
		if d != 0 {
			logDiv[i] = gfLog[d]
		}
	}
	result := make([]byte, n)
	for _, b := range data {
		factor := b ^ result[0]
		copy(result, result[1:])
		result[n-1] = 0
		if factor == 0 {
			continue
		}
		lf := gfLog[factor]
		for i := 0; i < n; i++ {
			if logDiv[i] >= 0 {
				result[i] ^= gfExp[logDiv[i]+lf]
			}
		}
	}
	return result
}

// GF(2^8) arithmetic modulo x^8 + x^4 + x^3 + x^2 + 1, through log and
// antilog tables built once at package init.
var gfExp [512]byte
var gfLog [256]int

func init() {
	x := 1
	for i := 0; i < 255; i++ {
		gfExp[i] = byte(x)
		gfLog[x] = i
		x <<= 1
		if x&0x100 != 0 {
			x ^= 0x11D
		}
	}
	for i := 255; i < 512; i++ {
		gfExp[i] = gfExp[i-255]
	}
}

// gfMul multiplies in GF(2^8).
func gfMul(x, y byte) byte {
	if x == 0 || y == 0 {
		return 0
	}
	return gfExp[gfLog[x]+gfLog[y]]
}

// numRawDataModules counts the modules left for data and error correction.
func numRawDataModules(ver int) int {
	result := (16*ver+128)*ver + 64
	if ver >= 2 {
		numAlign := ver/7 + 2
		result -= (25*numAlign-10)*numAlign - 55
		if ver >= 7 {
			result -= 36
		}
	}
	return result
}

// numDataCodewords is the data capacity in bytes of a version and level.
func numDataCodewords(ver int, ecc Ecc) int {
	return numRawDataModules(ver)/8 - eccCodewordsPerBlock[ecc][ver]*numEccBlocks[ecc][ver]
}

// ---- drawing ----

func (q *Code) set(x, y int, dark bool, isFunction []bool) {
	q.modules[y*q.size+x] = dark
	if isFunction != nil {
		isFunction[y*q.size+x] = true
	}
}

func (q *Code) drawFunctionPatterns(isFunction []bool) {
	for i := 0; i < q.size; i++ {
		q.set(6, i, i%2 == 0, isFunction)
		q.set(i, 6, i%2 == 0, isFunction)
	}
	q.drawFinder(3, 3, isFunction)
	q.drawFinder(q.size-4, 3, isFunction)
	q.drawFinder(3, q.size-4, isFunction)

	pos := alignmentPositions(q.version, q.size)
	last := len(pos) - 1
	for i := 0; i <= last; i++ {
		for j := 0; j <= last; j++ {
			if (i == 0 && j == 0) || (i == 0 && j == last) || (i == last && j == 0) {
				continue // finder corners
			}
			q.drawAlignment(pos[i], pos[j], isFunction)
		}
	}

	q.drawFormatBits(0, isFunction) // reserve the area; redrawn after masking
	q.drawVersion(isFunction)
}

func (q *Code) drawFinder(x, y int, isFunction []bool) {
	for dy := -4; dy <= 4; dy++ {
		for dx := -4; dx <= 4; dx++ {
			xx, yy := x+dx, y+dy
			if xx < 0 || yy < 0 || xx >= q.size || yy >= q.size {
				continue
			}
			d := chebyshev(dx, dy)
			q.set(xx, yy, d != 2 && d != 4, isFunction)
		}
	}
}

func (q *Code) drawAlignment(x, y int, isFunction []bool) {
	for dy := -2; dy <= 2; dy++ {
		for dx := -2; dx <= 2; dx++ {
			q.set(x+dx, y+dy, chebyshev(dx, dy) != 1, isFunction)
		}
	}
}

func chebyshev(dx, dy int) int {
	if dx < 0 {
		dx = -dx
	}
	if dy < 0 {
		dy = -dy
	}
	if dx > dy {
		return dx
	}
	return dy
}

func alignmentPositions(version, size int) []int {
	if version == 1 {
		return nil
	}
	numAlign := version/7 + 2
	step := (version*8 + numAlign*3 + 5) / (numAlign*4 - 4) * 2
	result := make([]int, numAlign)
	result[0] = 6
	pos := size - 7
	for i := numAlign - 1; i >= 1; i-- {
		result[i] = pos
		pos -= step
	}
	return result
}

// drawFormatBits writes the 15-bit format information twice.
func (q *Code) drawFormatBits(mask int, isFunction []bool) {
	data := q.ecc.formatBits()<<3 | mask
	rem := data
	for i := 0; i < 10; i++ {
		rem = (rem << 1) ^ ((rem >> 9) * 0x537)
	}
	bits := (data<<10 | rem) ^ 0x5412

	for i := 0; i <= 5; i++ {
		q.set(8, i, bit(bits, i), isFunction)
	}
	q.set(8, 7, bit(bits, 6), isFunction)
	q.set(8, 8, bit(bits, 7), isFunction)
	q.set(7, 8, bit(bits, 8), isFunction)
	for i := 9; i < 15; i++ {
		q.set(14-i, 8, bit(bits, i), isFunction)
	}
	for i := 0; i < 8; i++ {
		q.set(q.size-1-i, 8, bit(bits, i), isFunction)
	}
	for i := 8; i < 15; i++ {
		q.set(8, q.size-15+i, bit(bits, i), isFunction)
	}
	q.set(8, q.size-8, true, isFunction) // always dark
}

// drawVersion writes the 18-bit version information (version 7 and up).
func (q *Code) drawVersion(isFunction []bool) {
	if q.version < 7 {
		return
	}
	rem := q.version
	for i := 0; i < 12; i++ {
		rem = (rem << 1) ^ ((rem >> 11) * 0x1F25)
	}
	bits := q.version<<12 | rem
	for i := 0; i < 18; i++ {
		a := q.size - 11 + i%3
		b := i / 3
		q.set(a, b, bit(bits, i), isFunction)
		q.set(b, a, bit(bits, i), isFunction)
	}
}

// drawCodewords places the codewords in the zigzag order of the standard.
func (q *Code) drawCodewords(data []byte, isFunction []bool) {
	i := 0
	total := len(data) * 8
	for right := q.size - 1; right >= 1; right -= 2 {
		if right == 6 {
			right = 5 // skip the vertical timing pattern
		}
		upward := (right+1)&2 == 0
		for vert := 0; vert < q.size; vert++ {
			y := vert
			if upward {
				y = q.size - 1 - vert
			}
			for j := 0; j < 2; j++ {
				x := right - j
				idx := y*q.size + x
				if !isFunction[idx] && i < total {
					q.modules[idx] = (data[i>>3]>>uint(7-(i&7)))&1 != 0
					i++
				}
			}
		}
	}
}

// applyMask XORs the data modules with a mask pattern. Applying the same
// mask twice restores the original.
func (q *Code) applyMask(mask int, isFunction []bool) {
	for y := 0; y < q.size; y++ {
		for x := 0; x < q.size; x++ {
			idx := y*q.size + x
			if isFunction[idx] {
				continue
			}
			var invert bool
			switch mask {
			case 0:
				invert = (x+y)%2 == 0
			case 1:
				invert = y%2 == 0
			case 2:
				invert = x%3 == 0
			case 3:
				invert = (x+y)%3 == 0
			case 4:
				invert = (x/3+y/2)%2 == 0
			case 5:
				invert = x*y%2+x*y%3 == 0
			case 6:
				invert = (x*y%2+x*y%3)%2 == 0
			case 7:
				invert = ((x+y)%2+x*y%3)%2 == 0
			}
			if invert {
				q.modules[idx] = !q.modules[idx]
			}
		}
	}
}

// penalty scores the current symbol with the four rules of the standard;
// lower is better.
func (q *Code) penalty() int {
	n := q.size
	m := q.modules
	result := 0
	dark := 0

	// Rule 1 (runs of five or more) and rule 3 (finder-like patterns), on
	// rows then columns.
	for pass := 0; pass < 2; pass++ {
		for a := 0; a < n; a++ {
			run := 0
			var prev bool
			for b := 0; b < n; b++ {
				var c bool
				if pass == 0 {
					c = m[a*n+b]
				} else {
					c = m[b*n+a]
				}
				if b > 0 && c == prev {
					run++
				} else {
					if run >= 5 {
						result += run - 2
					}
					run = 1
					prev = c
				}
				if b >= 10 && finderLike(m, n, pass, a, b-10) {
					result += 40
				}
			}
			if run >= 5 {
				result += run - 2
			}
		}
	}

	// Rule 2: 2x2 blocks of one colour.
	for y := 0; y < n-1; y++ {
		for x := 0; x < n-1; x++ {
			c := m[y*n+x]
			if c == m[y*n+x+1] && c == m[(y+1)*n+x] && c == m[(y+1)*n+x+1] {
				result += 3
			}
		}
	}

	// Rule 4: balance of dark and light modules, 10 points per 5% away
	// from half.
	for _, c := range m {
		if c {
			dark++
		}
	}
	total := n * n
	k := (abs(dark*20-total*10)+total-1)/total - 1
	result += k * 10
	return result
}

// finder pattern 1:1:3:1:1 with four light modules on one side.
var (
	patternA = [11]bool{true, false, true, true, true, false, true, false, false, false, false}
	patternB = [11]bool{false, false, false, false, true, false, true, true, true, false, true}
)

func finderLike(m []bool, n, pass, a, start int) bool {
	matchA, matchB := true, true
	for i := 0; i < 11; i++ {
		var c bool
		if pass == 0 {
			c = m[a*n+start+i]
		} else {
			c = m[(start+i)*n+a]
		}
		if c != patternA[i] {
			matchA = false
		}
		if c != patternB[i] {
			matchB = false
		}
		if !matchA && !matchB {
			return false
		}
	}
	return true
}

func bit(x, i int) bool { return (x>>uint(i))&1 != 0 }

func abs(x int) int {
	if x < 0 {
		return -x
	}
	return x
}

// Tables from ISO/IEC 18004, indexed [ecc][version]; index 0 is unused.
var eccCodewordsPerBlock = [4][41]int{
	{-1, 7, 10, 15, 20, 26, 18, 20, 24, 30, 18, 20, 24, 26, 30, 22, 24, 28, 30, 28, 28, 28, 28, 30, 30, 26, 28, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30},
	{-1, 10, 16, 26, 18, 24, 16, 18, 22, 22, 26, 30, 22, 22, 24, 24, 28, 28, 26, 26, 26, 26, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28},
	{-1, 13, 22, 18, 26, 18, 24, 18, 22, 20, 24, 28, 26, 24, 20, 30, 24, 28, 28, 26, 30, 28, 30, 30, 30, 30, 28, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30},
	{-1, 17, 28, 22, 16, 22, 28, 26, 26, 24, 28, 24, 28, 22, 24, 24, 30, 28, 28, 26, 28, 30, 24, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30},
}

var numEccBlocks = [4][41]int{
	{-1, 1, 1, 1, 1, 1, 2, 2, 2, 2, 4, 4, 4, 4, 4, 6, 6, 6, 6, 7, 8, 8, 9, 9, 10, 12, 12, 12, 13, 14, 15, 16, 17, 18, 19, 19, 20, 21, 22, 24, 25},
	{-1, 1, 1, 1, 2, 2, 4, 4, 4, 5, 5, 5, 8, 9, 9, 10, 10, 11, 13, 14, 16, 17, 17, 18, 20, 21, 23, 25, 26, 28, 29, 31, 33, 35, 37, 38, 40, 43, 45, 47, 49},
	{-1, 1, 1, 2, 2, 4, 4, 6, 6, 8, 8, 8, 10, 12, 16, 12, 17, 16, 18, 21, 20, 23, 23, 25, 27, 29, 34, 34, 35, 38, 40, 43, 45, 48, 51, 53, 56, 59, 62, 65, 68},
	{-1, 1, 1, 2, 4, 4, 4, 5, 6, 8, 8, 11, 11, 16, 16, 18, 16, 19, 21, 25, 25, 25, 34, 30, 32, 35, 37, 40, 42, 45, 48, 51, 54, 57, 60, 63, 66, 70, 74, 77, 81},
}
