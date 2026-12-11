// Package fbzk is the Foul Brew ZK spike: a generic Groth16 (BN254) verifier for snarkjs proofs,
// using Gno's native crypto/bn254. Approach follows Hush's semaphore verifier (MIT, sontrh/hush).
package fbzk

import (
	"crypto/bn254"
	"encoding/hex"
	"strconv"
	"strings"
)

type VK struct {
	Alpha1, Beta2, Gamma2, Delta2 string
	IC                            []string
}

var (
	q = mustHex("30644e72e131a029b85045b68181585d97816a916871ca8d3c208c16d87cfd47")
	r = mustHex("30644e72e131a029b85045b68181585d2833e84879b9709143e1f593f0000001")

	verified int
	last     string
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

func parse(list string) [][]byte {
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

// Verify checks a Groth16 proof (8 packed values) against public signals.
func Verify(vk VK, pts [][]byte, pub [][]byte) bool {
	if len(pts) != 8 || len(pub)+1 != len(vk.IC) {
		return false
	}
	for _, s := range pub {
		if !below(s, r) {
			return false
		}
	}
	for _, c := range pts {
		if !below(c, q) {
			return false
		}
	}
	vkx := mustHex(vk.IC[0])
	for i, s := range pub {
		t := bn254.G1Mul(append(mustHex(vk.IC[i+1]), s...))
		if len(t) == 0 {
			return false
		}
		if vkx = bn254.G1Add(append(vkx, t...)); len(vkx) == 0 {
			return false
		}
	}
	in := make([]byte, 0, 4*192)
	in = append(in, negY(pts[0], pts[1])...)
	for i := 2; i < 6; i++ {
		in = append(in, pts[i]...)
	}
	in = append(in, mustHex(vk.Alpha1)...)
	in = append(in, mustHex(vk.Beta2)...)
	in = append(in, vkx...)
	in = append(in, mustHex(vk.Gamma2)...)
	in = append(in, pts[6]...)
	in = append(in, pts[7]...)
	in = append(in, mustHex(vk.Delta2)...)
	out := bn254.PairingCheck(in)
	return len(out) == 32 && out[31] == 1
}

// Check verifies a night proof on chain and records the outcome.
func Check(cur realm, proof, public string) string {
	pub := parse(public)
	if !Verify(nightVK, parse(proof), pub) {
		panic("invalid proof")
	}
	verified++
	last = "kind " + strconv.Itoa(int(pub[1][31])) + ", target " + strconv.Itoa(int(pub[2][31]))
	return last
}

func Render(_ string) string {
	return "# Foul Brew ZK spike\n\nProofs verified on chain: " + strconv.Itoa(verified) + "\n\nLast: " + last
}
