// Package gm evaluates GM1 bit-layer neural networks deterministically.
//
// A GM1 model is a stack of bit layers. Each neuron j holds a weight vector
// w_j and a threshold thr_j. For an input bit vector x of width nIn it counts
// agreement
//
//	agree_j = nIn - popcount(w_j XOR x)
//
// A hidden layer (mode 0) outputs bit j = (agree_j >= thr_j). The final layer
// (mode 1) outputs scores score_j = agree_j - thr_j, and the predicted class is
// the first index holding the highest score.
//
// Byte format (all integers little-endian, bits packed LSB-first):
//
//	header: "GM1" | u8 version (1) | u16 nInBits | u8 nLayers
//	layer:  u8 type (2 = bit layer) | u16 nIn | u16 nOut | u8 mode
//	        then per neuron: i16 thr | ceil(nIn/64) u64 weight words
//
// Parse validates the whole byte string before it allocates anything, then
// converts it into one []uint64 laid out for fast evaluation: pad bits are
// zeroed, thresholds are folded, and wide hidden layers are transposed so
// that 64 neurons are counted at once with a bit-sliced adder tree (count64).
// Eval returns exactly the integer results defined above.
//
// The package holds no state. Realms keep a *Model and call Eval on it.
package gm

import (
	"crypto/sha256"
	"encoding/hex"
	"strconv"
)

// Limits that Parse enforces.
const (
	// MaxBytes is the largest GM1 byte string Parse accepts.
	MaxBytes = 262144
	// MaxWidth is the largest input width and layer size (in bits/neurons).
	MaxWidth = 4096
	// MaxLayers is the largest number of layers in one model.
	MaxLayers = 16

	layerBit = 2 // layer type code of a bit layer
	version  = 1
)

// slicePerGroup: a hidden layer takes the bit-sliced path when
// nOut > slicePerGroup * groups, where groups = ceil(nOut/64), that is, more
// than slicePerGroup neurons per 64-neuron group on average. Measured with
// gno test: the crossover between the two paths is about 34-35 neurons per
// group. The choice changes gas only, never results.
const slicePerGroup = 34

// hdr is the number of header words per layer in Model.data:
// nIn, nOut, words, mode, sliced, groups, nb, off.
const hdr = 8

// Model is a parsed, validated GM1 model ready for Eval. Its fields are
// unexported, so a Model cannot be changed after Parse.
type Model struct {
	nIn     int    // input width in bits
	nBytes  int    // input length in bytes
	inWords int    // input length in 64-bit words
	nLayers int    // number of layers
	inMask  uint64 // mask of valid bits in the last input word
	single  bool   // every activation fits one word: scalar path
	data    []uint64
}

// u16 reads a little-endian uint16 at s[p].
func u16(s string, p int) int { return int(s[p]) | int(s[p+1])<<8 }

// u64 reads a little-endian uint64 at s[p].
func u64(s string, p int) uint64 {
	var v uint64
	for k := 7; k >= 0; k-- {
		v = v<<8 | uint64(s[p+k])
	}
	return v
}

// bitLen returns the number of bits needed to write v (0 for v <= 0).
func bitLen(v int) int {
	n := 0
	for v > 0 {
		n++
		v >>= 1
	}
	return n
}

// Hash returns the lowercase hex SHA-256 of b. Registries pin models by it.
func Hash(b string) string {
	sum := sha256.Sum256([]byte(b))
	return hex.EncodeToString(sum[:])
}

// Check validates GM1 bytes without building a Model. It panics with the
// same messages as Parse.
func Check(b string) {
	validate(b)
}

// validate walks the byte string and checks every structural rule before any
// allocation. It panics with a "gm: ..." message on the first rule broken:
//
//	"gm: model too large"         len(b) > MaxBytes
//	"gm: bad header"              short, wrong magic or wrong version
//	"gm: bad input width"         nInBits is 0 or above MaxWidth
//	"gm: bad layer count"         nLayers is 0 or above MaxLayers
//	"gm: truncated layer header"  fewer than 6 bytes left for a layer header
//	"gm: unsupported layer type"  type byte is not 2 (bit layer)
//	"gm: bad layer size"          nIn or nOut is 0 or above MaxWidth
//	"gm: layer width mismatch"    nIn differs from the previous width
//	"gm: bad mode"                mode is not 0 or 1
//	"gm: mode 1 must be last"     a mode-1 layer before the last layer
//	"gm: last layer must be mode 1"
//	"gm: truncated layer"         neuron data runs past the end
//	"gm: trailing bytes"          bytes left after the last layer
func validate(b string) {
	if len(b) > MaxBytes {
		panic("gm: model too large")
	}
	if len(b) < 7 || b[0:3] != "GM1" || b[3] != version {
		panic("gm: bad header")
	}
	nIn := u16(b, 4)
	if nIn == 0 || nIn > MaxWidth {
		panic("gm: bad input width")
	}
	nl := int(b[6])
	if nl == 0 || nl > MaxLayers {
		panic("gm: bad layer count")
	}
	prev := nIn
	p := 7
	for li := 0; li < nl; li++ {
		if p+6 > len(b) {
			panic("gm: truncated layer header")
		}
		if b[p] != layerBit {
			panic("gm: unsupported layer type")
		}
		ln, lo, mode := u16(b, p+1), u16(b, p+3), int(b[p+5])
		if ln == 0 || lo == 0 || ln > MaxWidth || lo > MaxWidth {
			panic("gm: bad layer size")
		}
		if ln != prev {
			panic("gm: layer width mismatch")
		}
		if mode > 1 {
			panic("gm: bad mode")
		}
		if mode == 1 && li != nl-1 {
			panic("gm: mode 1 must be last")
		}
		if mode == 0 && li == nl-1 {
			panic("gm: last layer must be mode 1")
		}
		words := (ln + 63) / 64
		p += 6
		if lo*(2+8*words) > len(b)-p {
			panic("gm: truncated layer")
		}
		p += lo * (2 + 8*words)
		prev = lo
	}
	if p != len(b) {
		panic("gm: trailing bytes")
	}
}

// Parse validates GM1 bytes (see validate for every panic message) and
// returns the Model in its fast layout. Call it once per model, at upload or
// deploy time; Eval is then cheap to call repeatedly.
func Parse(b string) *Model {
	validate(b)
	nIn := u16(b, 4)
	nl := int(b[6])
	m := &Model{nIn: nIn, nBytes: (nIn + 7) / 8, inWords: (nIn + 63) / 64,
		nLayers: nl, inMask: ^uint64(0), single: true}
	if r := nIn % 64; r != 0 {
		m.inMask = (uint64(1) << uint(r)) - 1
	}
	d := make([]uint64, hdr*nl)
	p := 7
	for li := 0; li < nl; li++ {
		ln, lo, mode := u16(b, p+1), u16(b, p+3), int(b[p+5])
		p += 6
		words := (ln + 63) / 64
		if ln > 64 || (mode == 0 && lo > 64) {
			m.single = false
		}
		var mask uint64 = ^uint64(0)
		if r := ln % 64; r != 0 {
			mask = (uint64(1) << uint(r)) - 1
		}
		// weights with pad bits zeroed, and thresholds
		wz := make([]uint64, lo*words)
		thr := make([]int, lo)
		for j := 0; j < lo; j++ {
			t := u16(b, p)
			if t >= 32768 {
				t -= 65536
			}
			thr[j] = t
			p += 2
			for k := 0; k < words; k++ {
				v := u64(b, p)
				if k == words-1 {
					v &= mask
				}
				wz[j*words+k] = v
				p += 8
			}
		}
		h := hdr * li
		d[h], d[h+1], d[h+2], d[h+3] = uint64(ln), uint64(lo), uint64(words), uint64(mode)
		d[h+7] = uint64(len(d))
		if mode == 1 {
			// score_j = (nIn - thr_j) - mismatches_j
			d = append(d, wz...)
			for j := 0; j < lo; j++ {
				d = append(d, uint64(int64(ln-thr[j])))
			}
			continue
		}
		// bit j is set when mismatches_j < U_j, U_j = nIn - thr_j + 1,
		// clamped to [0, nIn+1] so it fits nb bit planes
		ut := make([]uint64, lo)
		for j := 0; j < lo; j++ {
			t := ln - thr[j] + 1
			if t < 0 {
				t = 0
			}
			if t > ln+1 {
				t = ln + 1
			}
			ut[j] = uint64(t)
		}
		groups := (lo + 63) / 64
		if lo <= slicePerGroup*groups {
			d = append(d, wz...)
			d = append(d, ut...)
			continue
		}
		nb := bitLen(ln + 1)
		if nb < 7 {
			nb = 7 // a 64-input block count always comes as 7 planes
		}
		d[h+4], d[h+5], d[h+6] = 1, uint64(groups), uint64(nb)
		cols := make([]uint64, groups*words*64)
		u := make([]uint64, groups*nb)
		var a [64]uint64
		for g := 0; g < groups; g++ {
			for k := 0; k < words; k++ {
				for r := 0; r < 64; r++ {
					a[r] = 0
					if j := g*64 + r; j < lo {
						a[r] = wz[j*words+k]
					}
				}
				transpose64(&a)
				copy(cols[(g*words+k)*64:], a[:])
			}
		}
		for j := 0; j < lo; j++ {
			g, lane := j/64, uint64(1)<<uint(j%64)
			for bb := 0; bb < nb; bb++ {
				if (ut[j]>>uint(bb))&1 == 1 {
					u[g*nb+bb] |= lane
				}
			}
		}
		d = append(d, cols...)
		d = append(d, u...)
	}
	m.data = d
	return m
}

// InBits returns the model's input width in bits.
func (m *Model) InBits() int { return m.nIn }

// InBytes returns the input length Eval expects, in bytes: ceil(InBits/8).
func (m *Model) InBytes() int { return m.nBytes }

// Layers returns the number of layers.
func (m *Model) Layers() int { return m.nLayers }

// Classes returns the number of outputs (scores) of the final layer.
func (m *Model) Classes() int { return int(m.data[hdr*(m.nLayers-1)+1]) }

// Shape returns the layer widths joined by "-", for example "784-256-10".
func (m *Model) Shape() string {
	s := strconv.Itoa(m.nIn)
	for li := 0; li < m.nLayers; li++ {
		s += "-" + strconv.Itoa(int(m.data[hdr*li+1]))
	}
	return s
}

// EvalHex decodes a hex input string and calls Eval. It panics with
// "gm: bad input hex" when h is not valid hex, and otherwise as Eval does.
func (m *Model) EvalHex(h string) ([]int, int) {
	raw, err := hex.DecodeString(h)
	if err != nil {
		panic("gm: bad input hex")
	}
	return m.Eval(string(raw))
}

// Eval runs the model on input, InBytes() bytes with bits packed LSB-first
// (bit i is input[i/8]>>(i%8)&1). Bits at or above InBits() are ignored.
// It returns the final layer's scores and the predicted class, the first
// index with the highest score. It panics with "gm: bad input length" when
// len(input) != InBytes().
func (m *Model) Eval(input string) ([]int, int) {
	if len(input) != m.nBytes {
		panic("gm: bad input length")
	}
	if m.single {
		return m.evalSingle(input)
	}
	return m.evalWide(input)
}

// evalSingle is the path for models whose every activation fits one uint64.
// Popcounts are inlined (SWAR) on every path: a call costs more gas than the body.
func (m *Model) evalSingle(s string) ([]int, int) {
	var x uint64
	if len(s) == 8 {
		x = uint64(s[0]) | uint64(s[1])<<8 | uint64(s[2])<<16 | uint64(s[3])<<24 |
			uint64(s[4])<<32 | uint64(s[5])<<40 | uint64(s[6])<<48 | uint64(s[7])<<56
	} else {
		for i := len(s) - 1; i >= 0; i-- {
			x = x<<8 | uint64(s[i])
		}
	}
	x &= m.inMask
	d := m.data
	last := m.nLayers - 1
	for h := 0; h < hdr*last; h += hdr {
		off := int(d[h+7])
		if d[h+4] == 1 {
			c0, c1, c2, c3, c4, c5, c6 := count64(d[off:off+64], x)
			x = below7(d[off+64:off+71], c0, c1, c2, c3, c4, c5, c6)
			continue
		}
		n := int(d[h+1])
		ut := off + n
		var y uint64
		for j := 0; j < n; j++ {
			v := d[off+j] ^ x
			v -= (v >> 1) & 0x5555555555555555
			v = v&0x3333333333333333 + (v>>2)&0x3333333333333333
			v = (v + v>>4) & 0x0f0f0f0f0f0f0f0f
			if (v*0x0101010101010101)>>56 < d[ut+j] {
				y |= uint64(1) << uint(j)
			}
		}
		x = y
	}
	h := hdr * last
	off, n := int(d[h+7]), int(d[h+1])
	scores := make([]int, n)
	best, bs := 0, 0
	for j := 0; j < n; j++ {
		v := d[off+j] ^ x
		v -= (v >> 1) & 0x5555555555555555
		v = v&0x3333333333333333 + (v>>2)&0x3333333333333333
		v = (v + v>>4) & 0x0f0f0f0f0f0f0f0f
		sc := int(int64(d[off+n+j])) - int((v*0x0101010101010101)>>56)
		scores[j] = sc
		if j == 0 || sc > bs {
			best, bs = j, sc
		}
	}
	return scores, best
}

// below7 returns the lanes whose count (planes c0..c6, least significant
// first) is below U (planes u[0..6]), comparing from the top plane down.
func below7(u []uint64, c0, c1, c2, c3, c4, c5, c6 uint64) uint64 {
	lt := ^c6 & u[6]
	eq := ^(c6 ^ u[6])
	lt |= eq & ^c5 & u[5]
	eq &= ^(c5 ^ u[5])
	lt |= eq & ^c4 & u[4]
	eq &= ^(c4 ^ u[4])
	lt |= eq & ^c3 & u[3]
	eq &= ^(c3 ^ u[3])
	lt |= eq & ^c2 & u[2]
	eq &= ^(c2 ^ u[2])
	lt |= eq & ^c1 & u[1]
	eq &= ^(c1 ^ u[1])
	return lt | eq & ^c0 & u[0]
}

// evalWide is the path for models with activations wider than one word.
func (m *Model) evalWide(s string) ([]int, int) {
	x := make([]uint64, m.inWords)
	full := len(s) / 8
	for k := 0; k < full; k++ {
		o := 8 * k
		x[k] = uint64(s[o]) | uint64(s[o+1])<<8 | uint64(s[o+2])<<16 | uint64(s[o+3])<<24 |
			uint64(s[o+4])<<32 | uint64(s[o+5])<<40 | uint64(s[o+6])<<48 | uint64(s[o+7])<<56
	}
	for i := len(s) - 1; i >= 8*full; i-- {
		x[full] = x[full]<<8 | uint64(s[i])
	}
	x[m.inWords-1] &= m.inMask
	d := m.data
	last := m.nLayers - 1
	for h := 0; h < hdr*last; h += hdr {
		if d[h+4] == 1 {
			x = slicedLayer(d, h, x)
		} else {
			x = neuronLayer(d, h, x)
		}
	}
	h := hdr * last
	n, nw, off := int(d[h+1]), int(d[h+2]), int(d[h+7])
	ts := off + n*nw
	scores := make([]int, n)
	best, bs := 0, 0
	for j := 0; j < n; j++ {
		var e uint64
		base := off + j*nw
		for k := 0; k < nw; k++ {
			v := d[base+k] ^ x[k]
			v -= (v >> 1) & 0x5555555555555555
			v = v&0x3333333333333333 + (v>>2)&0x3333333333333333
			v = (v + v>>4) & 0x0f0f0f0f0f0f0f0f
			e += (v * 0x0101010101010101) >> 56
		}
		sc := int(int64(d[ts+j])) - int(e)
		scores[j] = sc
		if j == 0 || sc > bs {
			best, bs = j, sc
		}
	}
	return scores, best
}

// neuronLayer evaluates a hidden layer one neuron at a time.
func neuronLayer(d []uint64, h int, x []uint64) []uint64 {
	n, nw, off := int(d[h+1]), int(d[h+2]), int(d[h+7])
	ut := off + n*nw
	y := make([]uint64, (n+63)/64)
	for j := 0; j < n; j++ {
		var e uint64
		base := off + j*nw
		for k := 0; k < nw; k++ {
			v := d[base+k] ^ x[k]
			v -= (v >> 1) & 0x5555555555555555
			v = v&0x3333333333333333 + (v>>2)&0x3333333333333333
			v = (v + v>>4) & 0x0f0f0f0f0f0f0f0f
			e += (v * 0x0101010101010101) >> 56
		}
		if e < d[ut+j] {
			y[j/64] |= uint64(1) << uint(j%64)
		}
	}
	return y
}

// slicedLayer evaluates a hidden layer 64 neurons at a time: per group it
// counts each 64-input block with count64, adds the block counts as bit
// planes (ripple carry), then compares against U plane by plane.
func slicedLayer(d []uint64, h int, x []uint64) []uint64 {
	nw, groups, nb, off := int(d[h+2]), int(d[h+5]), int(d[h+6]), int(d[h+7])
	uo := off + groups*nw*64
	y := make([]uint64, groups)
	if nw == 1 {
		for g := 0; g < groups; g++ {
			c0, c1, c2, c3, c4, c5, c6 := count64(d[off+g*64:off+g*64+64], x[0])
			y[g] = below7(d[uo+g*nb:uo+g*nb+nb], c0, c1, c2, c3, c4, c5, c6)
		}
		return y
	}
	var acc [16]uint64 // count planes; nIn <= MaxWidth < 65536
	for g := 0; g < groups; g++ {
		for b := 0; b < nb; b++ {
			acc[b] = 0
		}
		for k := 0; k < nw; k++ {
			base := off + (g*nw+k)*64
			c0, c1, c2, c3, c4, c5, c6 := count64(d[base:base+64], x[k])
			// acc += c: planes 0..6 with carry, then ripple the carry up
			a := acc[0]
			acc[0] = a ^ c0
			cy := a & c0
			a = acc[1]
			acc[1] = a ^ c1 ^ cy
			cy = a&c1 | (a|c1)&cy
			a = acc[2]
			acc[2] = a ^ c2 ^ cy
			cy = a&c2 | (a|c2)&cy
			a = acc[3]
			acc[3] = a ^ c3 ^ cy
			cy = a&c3 | (a|c3)&cy
			a = acc[4]
			acc[4] = a ^ c4 ^ cy
			cy = a&c4 | (a|c4)&cy
			a = acc[5]
			acc[5] = a ^ c5 ^ cy
			cy = a&c5 | (a|c5)&cy
			a = acc[6]
			acc[6] = a ^ c6 ^ cy
			cy = a&c6 | (a|c6)&cy
			for b := 7; cy != 0 && b < nb; b++ {
				a = acc[b]
				acc[b] = a ^ cy
				cy = a & cy
			}
		}
		// lanes with acc < U, from the top plane down
		var lt uint64
		eq := ^uint64(0)
		u := uo + g*nb
		for b := nb - 1; b >= 0; b-- {
			c := acc[b]
			lt |= eq & ^c & d[u+b]
			eq &= ^(c ^ d[u+b])
		}
		y[g] = lt
	}
	return y
}

// transpose64 transposes a 64x64 bit matrix in place: afterwards bit j of
// a[i] is what bit i of a[j] was (Hacker's Delight 7-3, LSB-first).
func transpose64(a *[64]uint64) {
	m := uint64(0x00000000FFFFFFFF)
	for j := 32; j != 0; j >>= 1 {
		for k := 0; k < 64; k = (k + j + 1) &^ j {
			t := ((a[k] >> uint(j)) ^ a[k+j]) & m
			a[k] ^= t << uint(j)
			a[k+j] ^= t
		}
		m ^= m << uint(j>>1)
	}
}
