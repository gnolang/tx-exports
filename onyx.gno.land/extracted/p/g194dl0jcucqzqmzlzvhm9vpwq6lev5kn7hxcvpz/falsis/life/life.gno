// Package life is a deterministic Game of Life engine for Falsis.
//
// The board is a 64x64 torus (edges wrap around) stored as 64 rows of
// uint64. Bit c of row r is the cell at row r, column c. One call to Step
// advances one generation under the classic B3/S23 rule: a dead cell with
// exactly three live neighbours is born, a live cell with two or three live
// neighbours survives, every other cell is dead in the next generation.
//
// The engine is pure: no state, no randomness, no imports. The same source
// is compiled by the Gno VM on-chain and by Go off-chain, so a trace
// computed off-chain and a step recomputed on-chain agree bit for bit.
package life

const (
	// Size is the width and height of the board.
	Size = 64
	// ByteLen is the length of the canonical serialization.
	ByteLen = Size * 8
	// HexLen is the length of the canonical hex encoding.
	HexLen = ByteLen * 2
)

// Board is one generation. Row r, bit c is the cell (r, c).
type Board [Size]uint64

// rotl moves every cell one column up (column c-1 lands on c), wrapping.
func rotl(x uint64) uint64 { return (x << 1) | (x >> 63) }

// rotr moves every cell one column down (column c+1 lands on c), wrapping.
func rotr(x uint64) uint64 { return (x >> 1) | (x << 63) }

// Step returns the next generation of b. It computes all 64 cells of a row
// at once: the eight neighbour masks are summed with a bit-sliced counter
// (ones, twos, fours). Counting is modulo 8, which is safe because a count
// of 8 wraps to 0 and both 0 and 8 mean "dead next generation".
func Step(b Board) Board {
	var next Board
	for r := 0; r < Size; r++ {
		up := b[(r+Size-1)%Size]
		mid := b[r]
		dn := b[(r+1)%Size]

		var ones, twos, fours uint64
		ones, twos, fours = add(ones, twos, fours, rotl(up))
		ones, twos, fours = add(ones, twos, fours, up)
		ones, twos, fours = add(ones, twos, fours, rotr(up))
		ones, twos, fours = add(ones, twos, fours, rotl(mid))
		ones, twos, fours = add(ones, twos, fours, rotr(mid))
		ones, twos, fours = add(ones, twos, fours, rotl(dn))
		ones, twos, fours = add(ones, twos, fours, dn)
		ones, twos, fours = add(ones, twos, fours, rotr(dn))

		// count == 3, or count == 2 and alive.
		next[r] = twos &^ fours & (ones | mid)
	}
	return next
}

// add folds one neighbour mask into the bit-sliced counter.
func add(ones, twos, fours, x uint64) (uint64, uint64, uint64) {
	c1 := ones & x
	ones ^= x
	c2 := twos & c1
	twos ^= c1
	fours ^= c2
	return ones, twos, fours
}

// StepN applies Step n times.
func StepN(b Board, n int) Board {
	for i := 0; i < n; i++ {
		b = Step(b)
	}
	return b
}

// Get reports whether cell (r, c) is alive. Coordinates wrap.
func (b Board) Get(r, c int) bool {
	r = wrap(r)
	c = wrap(c)
	return b[r]&(uint64(1)<<uint(c)) != 0
}

// Set returns a copy of b with cell (r, c) set to alive. Coordinates wrap.
func (b Board) Set(r, c int, alive bool) Board {
	r = wrap(r)
	c = wrap(c)
	m := uint64(1) << uint(c)
	if alive {
		b[r] |= m
	} else {
		b[r] &^= m
	}
	return b
}

// Population is the number of live cells.
func (b Board) Population() int {
	n := 0
	for r := 0; r < Size; r++ {
		n += popcount(b[r])
	}
	return n
}

// Equal reports whether two boards are identical.
func (b Board) Equal(o Board) bool {
	for r := 0; r < Size; r++ {
		if b[r] != o[r] {
			return false
		}
	}
	return true
}

// Diff returns the cells alive in exactly one of the two boards.
func (b Board) Diff(o Board) Board {
	var d Board
	for r := 0; r < Size; r++ {
		d[r] = b[r] ^ o[r]
	}
	return d
}

func wrap(v int) int {
	v %= Size
	if v < 0 {
		v += Size
	}
	return v
}

// popcount is a branch-free SWAR population count (math/bits is not
// guaranteed to be available in every Gno stdlib).
func popcount(x uint64) int {
	x = x - ((x >> 1) & 0x5555555555555555)
	x = (x & 0x3333333333333333) + ((x >> 2) & 0x3333333333333333)
	x = (x + (x >> 4)) & 0x0f0f0f0f0f0f0f0f
	return int((x * 0x0101010101010101) >> 56)
}

// Bytes is the canonical serialization: 64 rows, each big-endian.
func (b Board) Bytes() []byte {
	out := make([]byte, ByteLen)
	for r := 0; r < Size; r++ {
		v := b[r]
		for i := 7; i >= 0; i-- {
			out[r*8+i] = byte(v)
			v >>= 8
		}
	}
	return out
}

// FromBytes parses the canonical serialization.
func FromBytes(p []byte) (Board, error) {
	var b Board
	if len(p) != ByteLen {
		return b, errorf("life: board must be " + itoa(ByteLen) + " bytes, got " + itoa(len(p)))
	}
	for r := 0; r < Size; r++ {
		var v uint64
		for i := 0; i < 8; i++ {
			v = (v << 8) | uint64(p[r*8+i])
		}
		b[r] = v
	}
	return b, nil
}

// Hex is the canonical lowercase hex encoding of Bytes.
func (b Board) Hex() string { return EncodeHex(b.Bytes()) }

// FromHex parses a board from its hex encoding.
func FromHex(s string) (Board, error) {
	if len(s) != HexLen {
		var b Board
		return b, errorf("life: board hex must be " + itoa(HexLen) + " chars, got " + itoa(len(s)))
	}
	p, err := DecodeHex(s)
	if err != nil {
		var b Board
		return b, err
	}
	return FromBytes(p)
}

// FromCells builds a board from (row, col) pairs placed at an offset.
func FromCells(offR, offC int, cells [][2]int) Board {
	var b Board
	for _, rc := range cells {
		b = b.Set(offR+rc[0], offC+rc[1], true)
	}
	return b
}

// Parse builds a board from rows of text, '#' or 'O' for alive, anything
// else for dead, placed with its top-left corner at (offR, offC).
func Parse(offR, offC int, rows []string) Board {
	var b Board
	for r, line := range rows {
		for c := 0; c < len(line); c++ {
			if line[c] == '#' || line[c] == 'O' {
				b = b.Set(offR+r, offC+c, true)
			}
		}
	}
	return b
}
