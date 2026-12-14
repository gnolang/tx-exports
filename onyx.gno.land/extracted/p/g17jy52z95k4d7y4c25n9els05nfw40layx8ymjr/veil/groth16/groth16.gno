// Package groth16 implements a production Groth16 ZK-SNARK verifier over the
// BN254 (alt_bn128) curve using Gno.land v1.8.1's native crypto/bn254
// EIP-196 / EIP-197 precompiles (G1Add, G1Mul, PairingCheck) and fixed-width
// 256-bit constant-size byte arithmetic (zero math/big dependency).
//
// Byte Layout (exact EIP-196 / EIP-197 standard):
//   - G1 point:  64 bytes  = x (32B BE) || y (32B BE)
//   - G2 point: 128 bytes  = x_imag (32B BE) || x_real (32B BE) || y_imag (32B BE) || y_real (32B BE)
//   - Proof:    256 bytes  = A (64B G1) || B (128B G2) || C (64B G1)
//
// Verification equation:
//   e(-A, B) * e(Alpha1, Beta2) * e(vk_x, Gamma2) * e(C, Delta2) == 1
//   where vk_x = IC[0] + sum_{i=0}^{k-1} publicInputs[i] * IC[i+1].
package groth16

import (
	"crypto/bn254"
	"encoding/hex"
	"errors"
	"strings"
)

const (
	G1Bytes    = 64
	G2Bytes    = 128
	ProofBytes = 256
)

// Scalar is a canonical 32-byte big-endian element in BN254 Fr: [0, ScalarModulus).
type Scalar [32]byte

// Hex returns the canonical 0x-prefixed 64-character lowercase hex encoding.
func (s Scalar) Hex() string {
	return "0x" + hex.EncodeToString(s[:])
}

// IsZero reports whether all 32 bytes are zero.
func (s Scalar) IsZero() bool {
	for i := 0; i < 32; i++ {
		if s[i] != 0 {
			return false
		}
	}
	return true
}

var (
	// FieldModulus is BN254 base field prime Fq:
	// 21888242871839275222246405745257275088696311157297823662689037894645226208583
	// = 0x30644e72e131a029b85045b68181585d97816a916871ca8d3c208c16d87cfd47
	FieldModulus = [32]byte{
		0x30, 0x64, 0x4e, 0x72, 0xe1, 0x31, 0xa0, 0x29,
		0xb8, 0x50, 0x45, 0xb6, 0x81, 0x81, 0x58, 0x5d,
		0x97, 0x81, 0x6a, 0x91, 0x68, 0x71, 0xca, 0x8d,
		0x3c, 0x20, 0x8c, 0x16, 0xd8, 0x7c, 0xfd, 0x47,
	}

	// ScalarModulus is BN254 scalar field order Fr:
	// 21888242871839275222246405745257275088548364400416034343698204186575808495617
	// = 0x30644e72e131a029b85045b68181585d2833e84879b9709143e1f593f0000001
	ScalarModulus = [32]byte{
		0x30, 0x64, 0x4e, 0x72, 0xe1, 0x31, 0xa0, 0x29,
		0xb8, 0x50, 0x45, 0xb6, 0x81, 0x81, 0x58, 0x5d,
		0x28, 0x33, 0xe8, 0x48, 0x79, 0xb9, 0x70, 0x91,
		0x43, 0xe1, 0xf5, 0x93, 0xf0, 0x00, 0x00, 0x01,
	}

	ScalarModulusDec = "21888242871839275222246405745257275088548364400416034343698204186575808495617"

	ErrInvalidVK          = errors.New("groth16: malformed verifying key")
	ErrInvalidProofLength = errors.New("groth16: proof must be exactly 256 bytes (512 hex chars)")
	ErrPublicInputCount   = errors.New("groth16: public input count does not match verifying key IC length")
	ErrScalarOutOfRange   = errors.New("groth16: public input must be in [0, Fr)")
	ErrPointNotReduced    = errors.New("groth16: G1 coordinate exceeds base field modulus Fq")
	ErrCurveOpFailed      = errors.New("groth16: native bn254 operation rejected malformed point")
)

// VerifyingKey holds a compiled Groth16 BN254 verifying key in exact EIP-196/197 encoding.
type VerifyingKey struct {
	Alpha1 []byte   // 64 bytes G1
	Beta2  []byte   // 128 bytes G2 (x_imag|x_real|y_imag|y_real)
	Gamma2 []byte   // 128 bytes G2
	Delta2 []byte   // 128 bytes G2
	IC     [][]byte // each 64 bytes G1; len(IC) == numPublicInputs + 1
}

// Proof holds a 256-byte Groth16 proof (A in G1, B in G2, C in G1).
type Proof struct {
	A []byte // 64 bytes
	B []byte // 128 bytes
	C []byte // 64 bytes
}

// cmp256 compares two big-endian 256-bit unsigned integers: -1 if a<b, 0 if a==b, +1 if a>b.
func cmp256(a, b [32]byte) int {
	for i := 0; i < 32; i++ {
		if a[i] < b[i] {
			return -1
		}
		if a[i] > b[i] {
			return 1
		}
	}
	return 0
}

// sub256 returns a - b for big-endian 256-bit unsigned integers (assumes a >= b).
func sub256(a, b [32]byte) [32]byte {
	var out [32]byte
	var borrow uint16
	for i := 31; i >= 0; i-- {
		diff := uint16(a[i]) - uint16(b[i]) - borrow
		out[i] = byte(diff)
		if diff > 0xff {
			borrow = 1
		} else {
			borrow = 0
		}
	}
	return out
}

// ParseScalar parses a decimal string or 0x-prefixed hex string into a canonical
// 32-byte big-endian Scalar and verifies 0 <= s < Fr.
func ParseScalar(raw string) (Scalar, error) {
	s := strings.TrimSpace(raw)
	if s == "" {
		return Scalar{}, ErrScalarOutOfRange
	}
	var out Scalar
	if strings.HasPrefix(s, "0x") || strings.HasPrefix(s, "0X") {
		h := s[2:]
		if len(h) == 0 || len(h) > 64 {
			return Scalar{}, ErrScalarOutOfRange
		}
		if len(h)%2 == 1 {
			h = "0" + h
		}
		b, err := hex.DecodeString(h)
		if err != nil || len(b) > 32 {
			return Scalar{}, ErrScalarOutOfRange
		}
		copy(out[32-len(b):], b)
	} else {
		// Exact base-10 accumulation over 256 bits with overflow guard
		for i := 0; i < len(s); i++ {
			c := s[i]
			if c < '0' || c > '9' {
				return Scalar{}, ErrScalarOutOfRange
			}
			carry := uint32(c - '0')
			for j := 31; j >= 0; j-- {
				val := uint32(out[j])*10 + carry
				out[j] = byte(val & 0xff)
				carry = val >> 8
			}
			if carry != 0 {
				return Scalar{}, ErrScalarOutOfRange
			}
		}
	}
	if cmp256([32]byte(out), ScalarModulus) >= 0 {
		return Scalar{}, ErrScalarOutOfRange
	}
	return out, nil
}

// MustHexVK constructs a VerifyingKey from hex-encoded EIP-196/197 points.
func MustHexVK(alpha1Hex, beta2Hex, gamma2Hex, delta2Hex string, icHex []string) *VerifyingKey {
	vk, err := ParseHexVK(alpha1Hex, beta2Hex, gamma2Hex, delta2Hex, icHex)
	if err != nil {
		panic(err.Error())
	}
	return vk
}

// ParseHexVK decodes and validates a hex-encoded VerifyingKey.
func ParseHexVK(alpha1Hex, beta2Hex, gamma2Hex, delta2Hex string, icHex []string) (*VerifyingKey, error) {
	a1, err := hex.DecodeString(alpha1Hex)
	if err != nil || len(a1) != G1Bytes {
		return nil, ErrInvalidVK
	}
	b2, err := hex.DecodeString(beta2Hex)
	if err != nil || len(b2) != G2Bytes {
		return nil, ErrInvalidVK
	}
	g2, err := hex.DecodeString(gamma2Hex)
	if err != nil || len(g2) != G2Bytes {
		return nil, ErrInvalidVK
	}
	d2, err := hex.DecodeString(delta2Hex)
	if err != nil || len(d2) != G2Bytes {
		return nil, ErrInvalidVK
	}
	if len(icHex) < 1 {
		return nil, ErrInvalidVK
	}
	ic := make([][]byte, len(icHex))
	for i, h := range icHex {
		pt, dErr := hex.DecodeString(h)
		if dErr != nil || len(pt) != G1Bytes {
			return nil, ErrInvalidVK
		}
		ic[i] = pt
	}
	return &VerifyingKey{
		Alpha1: a1,
		Beta2:  b2,
		Gamma2: g2,
		Delta2: d2,
		IC:     ic,
	}, nil
}

// ParseProofHex decodes a 512-character hex string into a 256-byte Groth16 Proof.
func ParseProofHex(proofHex string) (*Proof, error) {
	raw, err := hex.DecodeString(strings.TrimPrefix(strings.TrimSpace(proofHex), "0x"))
	if err != nil || len(raw) != ProofBytes {
		return nil, ErrInvalidProofLength
	}
	return &Proof{
		A: raw[0:64],
		B: raw[64:192],
		C: raw[192:256],
	}, nil
}

// NegateG1 returns -P = (x, Fq - y) for a 64-byte affine G1 point.
// Preserves the point at infinity (0, 0).
func NegateG1(pt []byte) ([]byte, error) {
	if len(pt) != G1Bytes {
		return nil, ErrInvalidProofLength
	}
	var x, y [32]byte
	copy(x[:], pt[:32])
	copy(y[:], pt[32:64])
	if cmp256(x, FieldModulus) >= 0 || cmp256(y, FieldModulus) >= 0 {
		return nil, ErrPointNotReduced
	}
	out := make([]byte, G1Bytes)
	if Scalar(x).IsZero() && Scalar(y).IsZero() {
		return out, nil
	}
	negY := sub256(FieldModulus, y)
	copy(out[:32], x[:])
	copy(out[32:64], negY[:])
	return out, nil
}

// Verify checks a Groth16 proof against vk and publicInputs using Gno.land's
// native crypto/bn254 precompiles (G1Mul, G1Add, PairingCheck).
func Verify(vk *VerifyingKey, proof *Proof, publicInputs []Scalar) (bool, error) {
	if vk == nil || len(vk.Alpha1) != G1Bytes || len(vk.Beta2) != G2Bytes ||
		len(vk.Gamma2) != G2Bytes || len(vk.Delta2) != G2Bytes || len(vk.IC) < 1 {
		return false, ErrInvalidVK
	}
	if proof == nil || len(proof.A) != G1Bytes || len(proof.B) != G2Bytes || len(proof.C) != G1Bytes {
		return false, ErrInvalidProofLength
	}
	if len(publicInputs)+1 != len(vk.IC) {
		return false, ErrPublicInputCount
	}

	// 1. Compute vk_x = IC[0] + sum(publicInputs[i] * IC[i+1])
	vkX := make([]byte, G1Bytes)
	copy(vkX, vk.IC[0])

	mulBuf := make([]byte, bn254.G1MulInputSize)
	addBuf := make([]byte, bn254.G1AddInputSize)

	for i, scalar := range publicInputs {
		if cmp256([32]byte(scalar), ScalarModulus) >= 0 {
			return false, ErrScalarOutOfRange
		}
		if scalar.IsZero() {
			continue
		}
		copy(mulBuf[:64], vk.IC[i+1])
		copy(mulBuf[64:96], scalar[:])
		term := bn254.G1Mul(mulBuf)
		if len(term) != G1Bytes {
			return false, ErrCurveOpFailed
		}
		copy(addBuf[:64], vkX)
		copy(addBuf[64:128], term)
		sum := bn254.G1Add(addBuf)
		if len(sum) != G1Bytes {
			return false, ErrCurveOpFailed
		}
		vkX = sum
	}

	// 2. Negate proof.A over Fq
	negA, err := NegateG1(proof.A)
	if err != nil {
		return false, err
	}

	// 3. Evaluate e(-A, B) * e(Alpha1, Beta2) * e(vk_x, Gamma2) * e(C, Delta2) == 1
	pairingIn := make([]byte, 4*bn254.PairingChunkSize)
	copy(pairingIn[0:64], negA)
	copy(pairingIn[64:192], proof.B)
	copy(pairingIn[192:256], vk.Alpha1)
	copy(pairingIn[256:384], vk.Beta2)
	copy(pairingIn[384:448], vkX)
	copy(pairingIn[448:576], vk.Gamma2)
	copy(pairingIn[576:640], proof.C)
	copy(pairingIn[640:768], vk.Delta2)

	out := bn254.PairingCheck(pairingIn)
	if len(out) != bn254.PairingOutputSize {
		return false, ErrCurveOpFailed
	}
	for i := 0; i < 31; i++ {
		if out[i] != 0 {
			return false, nil
		}
	}
	return out[31] == 1, nil
}

// VerifyHex is a convenience wrapper taking hex-encoded proof + decimal/0x-hex scalars.
func VerifyHex(vk *VerifyingKey, proofHex string, publicScalars []string) (bool, error) {
	proof, err := ParseProofHex(proofHex)
	if err != nil {
		return false, err
	}
	inputs := make([]Scalar, len(publicScalars))
	for i, s := range publicScalars {
		v, pErr := ParseScalar(s)
		if pErr != nil {
			return false, pErr
		}
		inputs[i] = v
	}
	return Verify(vk, proof, inputs)
}
