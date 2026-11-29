// Package poseidon is circomlib's Poseidon hash with two inputs (t = 3) over the BN254 scalar field:
// the hash Semaphore uses for identities, nullifiers and its Merkle tree.
//
// Multiplying 256-bit numbers in Gno code costs about 770k gas each, so this package never does it.
// All the arithmetic goes through the native crypto/modexp:
//
//   - the S-box x^5 is ModExp(x, 5, p);
//   - a product y*s is the middle 64-byte window of the exact square (y*2^512 + s)^2, taken modulo
//     2^1536 so that nothing wraps (the window holds 2*y*s; the stored multipliers are halved);
//   - a sum is one ModExp(concat(slots...), 1, p): each 64-byte slot of a concatenation weighs
//     rho^k with rho = 2^512 mod p, and the stored multipliers and constants are divided by
//     rho^k in advance (tools/gen_poseidon.py).
//
// It follows circomlib's optimized round structure (sparse matrices in the 57 partial rounds),
// and the results equal circomlibjs poseidon2.
package poseidon

import "crypto/modexp"

const slot = 64

var (
	p      = []byte(pBytes)
	sqMod  = append([]byte{1}, make([]byte, 3*slot)...) // 2^1536
	two    = []byte{2}
	five   = []byte{5}
	one    = []byte{1}
	zero32 = make([]byte, 32)
)

const pBytes = "\x30\x64\x4e\x72\xe1\x31\xa0\x29\xb8\x50\x45\xb6\x81\x81\x58\x5d\x28\x33\xe8\x48\x79\xb9\x70\x91\x43\xe1\xf5\x93\xf0\x00\x00\x01"

// c returns the 32-byte constant number i after offset off.
func c(off, i int) []byte {
	return []byte(constants[off+32*i : off+32*i+32])
}

// The scratch buffer of a product: y | 32 zero bytes | s.
type scratch struct {
	z []byte
}

func newScratch() *scratch { return &scratch{z: make([]byte, 96)} }

// product appends the 64-byte window 2*y*s to out.
func (sc *scratch) product(out, y, s []byte) []byte {
	copy(sc.z[0:32], y)
	copy(sc.z[64:96], s)
	sq := modexp.ModExp(sc.z, two, sqMod)
	return append(out, sq[65:129]...)
}

// slotOf appends a 32-byte value as a 64-byte slot.
func slotOf(out, v []byte) []byte {
	return append(append(out, zero32...), v...)
}

func reduce(parts []byte) []byte {
	return modexp.ModExp(parts, one, p)
}

func pow5(x []byte) []byte {
	return modexp.ModExp(x, five, p)
}

// IsField reports whether b is a 32-byte big-endian value below the field modulus.
func IsField(b []byte) bool {
	if len(b) != 32 {
		return false
	}
	for i := 0; i < 32; i++ {
		if b[i] != p[i] {
			return b[i] < p[i]
		}
	}
	return false
}

// Hash2 returns Poseidon([a, b]) as 32 bytes, big-endian. It panics unless a and b are field
// elements (IsField).
func Hash2(a, b []byte) []byte {
	if !IsField(a) || !IsField(b) {
		panic("poseidon: input is not a 32-byte field element")
	}
	sc := newScratch()
	s := [3][]byte{zero32, a, b}
	for i := 0; i < 3; i++ {
		s[i] = reduce(slotOf(slotOf(make([]byte, 0, 2*slot), c(initOffset, i)), s[i]))
	}
	for l := 0; l < 4; l++ {
		s = fullRound(sc, l, s)
	}
	for r := 0; r < partialRounds; r++ {
		row := partialOffset + r*8*32
		x := pow5(s[0])
		parts := make([]byte, 0, 4*slot)
		parts = sc.product(parts, c(row, 0), x)
		parts = sc.product(parts, c(row, 1), s[1])
		parts = sc.product(parts, c(row, 2), s[2])
		s0 := reduce(slotOf(parts, c(row, 3)))
		var next [3][]byte
		next[0] = s0
		for k := 1; k <= 2; k++ {
			parts = sc.product(make([]byte, 0, 3*slot), c(row, 2+2*k), x)
			parts = slotOf(parts, c(row, 3+2*k))
			next[k] = reduce(slotOf(parts, s[k]))
		}
		s = next
	}
	for l := 4; l < 8; l++ {
		s = fullRound(sc, l, s)
	}
	return s[0]
}

const partialRounds = 57

// fullRound applies full layer l: the S-box on every element, then the folded mixing.
func fullRound(sc *scratch, l int, s [3][]byte) [3][]byte {
	var x [3][]byte
	for i := 0; i < 3; i++ {
		x[i] = pow5(s[i])
	}
	var out [3][]byte
	for i := 0; i < 3; i++ {
		row := fullOffset + (l*3+i)*4*32
		parts := make([]byte, 0, 4*slot)
		for j := 0; j < 3; j++ {
			parts = sc.product(parts, c(row, j), x[j])
		}
		out[i] = reduce(slotOf(parts, c(row, 3)))
	}
	return out
}
