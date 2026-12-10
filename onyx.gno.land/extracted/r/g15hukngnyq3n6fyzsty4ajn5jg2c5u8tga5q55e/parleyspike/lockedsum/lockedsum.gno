// Package lockedsum is a spike: can a realm add locked numbers without
// opening them?
//
// A locked number is an ElGamal ciphertext over BN254 G1: two points
// (C1, C2). Adding two locked numbers is adding their points. Only the
// holder of the private key can open the total.
package lockedsum

import (
	"crypto/bn254"
	"encoding/hex"
)

const pointSize = 64

var (
	sumC1 = make([]byte, pointSize) // the point at infinity: a locked zero
	sumC2 = make([]byte, pointSize)
	count int
)

func unhex(s string) []byte {
	b, err := hex.DecodeString(s)
	if err != nil {
		panic("bad hex")
	}
	return b
}

func add(p, q []byte) []byte {
	buf := make([]byte, 0, 2*pointSize)
	buf = append(buf, p...)
	buf = append(buf, q...)
	out := bn254.G1Add(buf)
	if out == nil {
		panic("not a point on the curve")
	}
	return out
}

// Add adds one locked number to the running total.
func Add(cur realm, c1, c2 string) int {
	a, b := unhex(c1), unhex(c2)
	if len(a) != pointSize || len(b) != pointSize {
		panic("each part must be 64 bytes")
	}
	sumC1 = add(sumC1, a)
	sumC2 = add(sumC2, b)
	count++
	return count
}

func Count() int { return count }

// Total returns the locked total as hex: C1 then C2.
func Total() string { return hex.EncodeToString(sumC1) + hex.EncodeToString(sumC2) }

func Render(_ string) string { return "locked sum spike" }
