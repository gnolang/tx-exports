package pool

import (
	"crypto/bn254"
	"encoding/hex"
	"strconv"
	"strings"
)

const (
	fieldOrder = "30644e72e131a029b85045b68181585d2833e84879b9709143e1f593f0000001"
	minusOne   = "30644e72e131a029b85045b68181585d2833e84879b9709143e1f593f0000000"
)

type verifyingKey struct {
	alphaNeg, beta, gamma, delta string
	ic                           []string
}

// verify checks a Groth16 proof laid out as A (G1) | B (G2) | C (G1) in hex.
func (vk *verifyingKey) verify(proof string, inputs ...string) bool {
	if len(proof) != 512 || !isLowerHex(proof) || len(inputs)+1 != len(vk.ic) {
		return false
	}
	acc := unhex(vk.ic[0])
	for i, in := range inputs {
		acc = bn254.G1Add(append(acc, bn254.G1Mul(unhex(vk.ic[i+1]+in))...))
	}
	negX := bn254.G1Mul(append(acc, unhex(minusOne)...))
	negC := bn254.G1Mul(unhex(proof[384:] + minusOne))
	if negX == nil || negC == nil {
		return false
	}
	buf := unhex(proof[:384] + vk.alphaNeg + vk.beta)
	buf = append(buf, negX...)
	buf = append(buf, unhex(vk.gamma)...)
	buf = append(buf, negC...)
	buf = append(buf, unhex(vk.delta)...)
	res := bn254.PairingCheck(buf)
	return len(res) == bn254.PairingOutputSize && res[len(res)-1] == 1
}

func assertField(s string) {
	if len(s) != 64 || !isLowerHex(s) || s >= fieldOrder {
		panic("not a canonical field element")
	}
}

func isLowerHex(s string) bool {
	for i := 0; i < len(s); i++ {
		c := s[i]
		if (c < '0' || c > '9') && (c < 'a' || c > 'f') {
			return false
		}
	}
	return true
}

func intField(i int) string {
	s := strconv.FormatInt(int64(i), 16)
	return strings.Repeat("0", 64-len(s)) + s
}

func unhex(s string) []byte {
	b, err := hex.DecodeString(s)
	if err != nil {
		panic(err)
	}
	return b
}
