// Package groth16 checks Groth16 zero-knowledge proofs over the BN254 curve.
//
// It is a small, general checker: give it a verifying key, a proof and the
// public inputs, and it answers true or false. It knows nothing about any
// one circuit, so any realm can import it for its own circuit.
//
// All values use the byte layout of Gno's crypto/bn254 package:
//
//	field element  32 bytes, big-endian
//	G1 point       x | y                              (64 bytes)
//	G2 point       x_imag | x_real | y_imag | y_real  (128 bytes)
//
// The check is the standard Groth16 equation:
//
//	e(-A, B) * e(alpha, beta) * e(vkx, gamma) * e(C, delta) == 1
//
// where vkx = IC[0] + sum(input[i] * IC[i+1]).
package groth16

import (
	"crypto/bn254"
)

const (
	// FieldSize is the byte length of one field element.
	FieldSize = 32
	// G1Size is the byte length of one G1 point.
	G1Size = 64
	// G2Size is the byte length of one G2 point.
	G2Size = 128
	// MaxInputs caps the number of public inputs a key may have, which caps
	// the work one Verify call can cost.
	MaxInputs = 64
)

// baseModulus is the BN254 base field modulus p. Point coordinates are
// numbers below p.
var baseModulus = []byte{
	0x30, 0x64, 0x4e, 0x72, 0xe1, 0x31, 0xa0, 0x29, 0xb8, 0x50, 0x45, 0xb6, 0x81, 0x81, 0x58, 0x5d,
	0x97, 0x81, 0x6a, 0x91, 0x68, 0x71, 0xca, 0x8d, 0x3c, 0x20, 0x8c, 0x16, 0xd8, 0x7c, 0xfd, 0x47,
}

// scalarModulus is the BN254 scalar field modulus r. Public inputs are
// numbers below r.
var scalarModulus = []byte{
	0x30, 0x64, 0x4e, 0x72, 0xe1, 0x31, 0xa0, 0x29, 0xb8, 0x50, 0x45, 0xb6, 0x81, 0x81, 0x58, 0x5d,
	0x28, 0x33, 0xe8, 0x48, 0x79, 0xb9, 0x70, 0x91, 0x43, 0xe1, 0xf5, 0x93, 0xf0, 0x00, 0x00, 0x01,
}

// VerifyingKey is the public key for one circuit.
type VerifyingKey struct {
	Alpha []byte   // G1
	Beta  []byte   // G2
	Gamma []byte   // G2
	Delta []byte   // G2
	IC    [][]byte // G1 points: one more than the number of public inputs
}

// Proof is one Groth16 proof.
type Proof struct {
	A []byte // G1
	B []byte // G2
	C []byte // G1
}

// WellFormed reports whether every part of the key has the right length and
// the key has at least one and at most MaxInputs public inputs. It is cheap
// and does not check that the points are on the curve; Valid does that.
func (vk VerifyingKey) WellFormed() bool {
	if len(vk.Alpha) != G1Size || len(vk.Beta) != G2Size ||
		len(vk.Gamma) != G2Size || len(vk.Delta) != G2Size {
		return false
	}
	if len(vk.IC) < 2 || len(vk.IC) > MaxInputs+1 {
		return false
	}
	for _, p := range vk.IC {
		if len(p) != G1Size {
			return false
		}
	}
	return true
}

// NumInputs is the number of public inputs the key expects.
func (vk VerifyingKey) NumInputs() int {
	return len(vk.IC) - 1
}

// Valid reports whether the key is well formed and every point in it is a
// real point on the curve (and, for the G2 points, in the right subgroup).
//
// A realm should call Valid once, when it stores a key. Verify does not need
// it to be safe: a key with a bad point makes every Verify call answer
// false. Valid exists so a bad key is caught when it is set, not later.
func (vk VerifyingKey) Valid() bool {
	if !vk.WellFormed() {
		return false
	}
	infinity := make([]byte, G1Size)
	if _, ok := g1Add(vk.Alpha, infinity); !ok {
		return false
	}
	for _, p := range vk.IC {
		if _, ok := g1Add(p, infinity); !ok {
			return false
		}
	}
	for _, q := range [][]byte{vk.Beta, vk.Gamma, vk.Delta} {
		// Pairing the point at infinity with q answers "one" exactly when q
		// is an acceptable G2 point.
		if !isOne(bn254.PairingCheck(concat(infinity, q))) {
			return false
		}
	}
	return true
}

// Verify reports whether proof is a valid proof for the given public inputs
// under vk. It never panics on bad input: anything malformed answers false.
//
// Each input must be exactly 32 bytes and a number below the scalar modulus.
// An input at or above the modulus is refused, because it would stand for
// the same number as a smaller one and let two different-looking inputs
// share one proof.
func Verify(vk VerifyingKey, proof Proof, inputs [][]byte) bool {
	if !vk.WellFormed() {
		return false
	}
	if len(inputs) != vk.NumInputs() {
		return false
	}
	if len(proof.A) != G1Size || len(proof.B) != G2Size || len(proof.C) != G1Size {
		return false
	}
	for _, in := range inputs {
		if !InField(in) {
			return false
		}
	}

	// vkx = IC[0] + sum(input[i] * IC[i+1])
	vkx := vk.IC[0]
	for i, in := range inputs {
		term, ok := g1Mul(vk.IC[i+1], in)
		if !ok {
			return false
		}
		vkx, ok = g1Add(vkx, term)
		if !ok {
			return false
		}
	}

	negA, ok := negateG1(proof.A)
	if !ok {
		return false
	}

	input := make([]byte, 0, 4*bn254.PairingChunkSize)
	input = append(input, negA...)
	input = append(input, proof.B...)
	input = append(input, vk.Alpha...)
	input = append(input, vk.Beta...)
	input = append(input, vkx...)
	input = append(input, vk.Gamma...)
	input = append(input, proof.C...)
	input = append(input, vk.Delta...)

	return isOne(bn254.PairingCheck(input))
}

// InField reports whether b is exactly 32 bytes and a number below the
// scalar modulus, which is what every public input of a proof must be. A
// realm can use it to refuse, early, a value that no proof could ever be
// checked against.
func InField(b []byte) bool {
	return len(b) == FieldSize && less(b, scalarModulus)
}

// g1Add returns p + q. ok is false if either input is not a 64-byte point on
// the curve.
//
// Gno's curve functions report failure with an EMPTY slice, not nil, so the
// result's length is what must be checked. A check written as "== nil" would
// miss every failure, and the empty result would then be read by the next
// call as "nothing to add".
func g1Add(p, q []byte) ([]byte, bool) {
	if len(p) != G1Size || len(q) != G1Size {
		return nil, false
	}
	out := bn254.G1Add(concat(p, q))
	if len(out) != G1Size {
		return nil, false
	}
	return out, true
}

// g1Mul returns scalar * p. ok is false if p is not a 64-byte point on the
// curve or scalar is not 32 bytes. See g1Add for why length is checked.
func g1Mul(p, scalar []byte) ([]byte, bool) {
	if len(p) != G1Size || len(scalar) != FieldSize {
		return nil, false
	}
	out := bn254.G1Mul(concat(p, scalar))
	if len(out) != G1Size {
		return nil, false
	}
	return out, true
}

// negateG1 returns the point (x, p - y). The point at infinity, written as
// all zeros, is its own negative. A coordinate at or above p is refused.
func negateG1(point []byte) ([]byte, bool) {
	x := point[:FieldSize]
	y := point[FieldSize:]
	if !less(x, baseModulus) || !less(y, baseModulus) {
		return nil, false
	}
	out := make([]byte, G1Size)
	copy(out, x)
	if isZero(y) {
		return out, true
	}
	// out.y = p - y, with y < p, so no borrow is left at the end.
	borrow := 0
	for i := FieldSize - 1; i >= 0; i-- {
		d := int(baseModulus[i]) - int(y[i]) - borrow
		if d < 0 {
			d += 256
			borrow = 1
		} else {
			borrow = 0
		}
		out[FieldSize+i] = byte(d)
	}
	return out, true
}

// less reports whether a < b for two equal-length big-endian numbers.
func less(a, b []byte) bool {
	for i := 0; i < len(a); i++ {
		if a[i] != b[i] {
			return a[i] < b[i]
		}
	}
	return false
}

func isZero(b []byte) bool {
	for _, v := range b {
		if v != 0 {
			return false
		}
	}
	return true
}

// isOne reports whether out is the 32-byte number one, which is how the
// pairing check says "the product is the identity".
func isOne(out []byte) bool {
	if len(out) != bn254.PairingOutputSize {
		return false
	}
	for i := 0; i < bn254.PairingOutputSize-1; i++ {
		if out[i] != 0 {
			return false
		}
	}
	return out[bn254.PairingOutputSize-1] == 1
}

func concat(a, b []byte) []byte {
	out := make([]byte, 0, len(a)+len(b))
	out = append(out, a...)
	out = append(out, b...)
	return out
}
