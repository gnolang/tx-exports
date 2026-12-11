// Package groth16 verifies Groth16 proofs over BN254 made with snarkjs, using Gno's native
// crypto/bn254 precompiles (G1Add, G1Mul, PairingCheck).
//
// The pairing layout follows the Semaphore verifier in Hush (MIT, github.com/sontrh/hush).
// Field elements are 32-byte big-endian values; G2 points use the EVM order (imaginary part first).
package groth16

import (
	"crypto/bn254"
	"encoding/hex"
	"strconv"
	"strings"
)

// VK is a verification key as hex strings (G1: x||y, G2: x.im||x.re||y.im||y.re).
type VK struct {
	Alpha1, Beta2, Gamma2, Delta2 string
	IC                            []string
}

var (
	q = mustHex("30644e72e131a029b85045b68181585d97816a916871ca8d3c208c16d87cfd47")
	r = mustHex("30644e72e131a029b85045b68181585d2833e84879b9709143e1f593f0000001")
)

func mustHex(s string) []byte {
	b, err := hex.DecodeString(s)
	if err != nil {
		panic(err)
	}
	return b
}

func below(a, m []byte) bool {
	if len(a) != 32 {
		return false
	}
	for i := 0; i < 32; i++ {
		if a[i] != m[i] {
			return a[i] < m[i]
		}
	}
	return false
}

func negY(x, y []byte) []byte {
	out := append(append([]byte{}, x...), make([]byte, 32)...)
	zero := true
	for _, c := range y {
		zero = zero && c == 0
	}
	if zero {
		return out
	}
	borrow := 0
	for i := 31; i >= 0; i-- {
		d := int(q[i]) - int(y[i]) - borrow
		borrow = 0
		if d < 0 {
			d += 256
			borrow = 1
		}
		out[32+i] = byte(d)
	}
	return out
}

// ParseList parses comma-separated 32-byte hex values. It panics on malformed input.
// Meant for tests and tools; on chain, build public inputs from realm state instead.
func ParseList(list string) [][]byte {
	parts := strings.Split(list, ",")
	out := make([][]byte, len(parts))
	for i, p := range parts {
		b, err := hex.DecodeString(strings.TrimSpace(p))
		if err != nil || len(b) != 32 {
			panic("bad 32-byte value at " + strconv.Itoa(i))
		}
		out[i] = b
	}
	return out
}

// Key is a verification key decoded once (see NewKey), ready for Verify.
type Key struct {
	alpha, beta, gamma, delta []byte
	ic                        [][]byte
}

// NewKey decodes a hex verification key. Call it once, at package init.
func NewKey(vk VK) *Key {
	k := &Key{alpha: mustHex(vk.Alpha1), beta: mustHex(vk.Beta2), gamma: mustHex(vk.Gamma2), delta: mustHex(vk.Delta2)}
	for _, p := range vk.IC {
		k.ic = append(k.ic, mustHex(p))
	}
	return k
}

// Inputs is the number of public signals the key expects.
func (k *Key) Inputs() int { return len(k.ic) - 1 }

// ParseProof decodes a proof sent as 512 hex characters (A.x, A.y, B as 4 values, C.x, C.y).
func ParseProof(s string) ([]byte, bool) {
	if len(s) != 512 {
		return nil, false
	}
	b, err := hex.DecodeString(s)
	if err != nil {
		return nil, false
	}
	return b, true
}

// Verify checks a 256-byte Groth16 proof against the public signals (32-byte big-endian
// values, in the order snarkjs writes public.json: outputs first, then public inputs).
// It returns false, never panics, on malformed input.
func Verify(k *Key, proof []byte, pub [][]byte) bool {
	if len(proof) != 256 || len(pub) != len(k.ic)-1 {
		return false
	}
	for _, s := range pub {
		if !below(s, r) {
			return false
		}
	}
	for i := 0; i < 8; i++ {
		if !below(proof[32*i:32*i+32], q) {
			return false
		}
	}
	vkx := k.ic[0]
	for i, s := range pub {
		if isZero(s) {
			continue // 0 * IC[i+1] adds nothing
		}
		t := bn254.G1Mul(append(append([]byte{}, k.ic[i+1]...), s...))
		if len(t) == 0 {
			return false
		}
		if vkx = bn254.G1Add(append(append([]byte{}, vkx...), t...)); len(vkx) == 0 {
			return false
		}
	}
	in := make([]byte, 0, 4*192)
	in = append(in, negY(proof[0:32], proof[32:64])...)
	in = append(in, proof[64:192]...)
	in = append(in, k.alpha...)
	in = append(in, k.beta...)
	in = append(in, vkx...)
	in = append(in, k.gamma...)
	in = append(in, proof[192:256]...)
	in = append(in, k.delta...)
	out := bn254.PairingCheck(in)
	return len(out) == 32 && out[31] == 1
}

func isZero(b []byte) bool {
	for _, c := range b {
		if c != 0 {
			return false
		}
	}
	return true
}
