package field

import (
	"encoding/hex"
	"testing"
)

func mustHex32(s string) [32]byte {
	b, err := hex.DecodeString(s)
	if err != nil || len(b) != 32 {
		panic("invalid hex32: " + s)
	}
	var out [32]byte
	copy(out[:], b)
	return out
}

func TestBasicArithmetic(t *testing.T) {
	z := Zero()
	one := One()
	if !z.IsZero() {
		t.Fatal("Zero() must be zero")
	}
	if one.IsZero() {
		t.Fatal("One() must not be zero")
	}

	// 1 + 1 == 2, 2 * 3 == 6, 6 - 4 == 2
	two := Add(one, one)
	if !Equal(two, FromUint64(2)) {
		t.Fatal("1 + 1 != 2")
	}
	six := Mul(two, FromUint64(3))
	if !Equal(six, FromUint64(6)) {
		t.Fatal("2 * 3 != 6")
	}
	back := Sub(six, FromUint64(4))
	if !Equal(back, two) {
		t.Fatal("6 - 4 != 2")
	}

	// Pow5(3) == 243
	p5 := Pow5(FromUint64(3))
	if !Equal(p5, FromUint64(243)) {
		t.Fatal("3^5 != 243")
	}
}

func TestModulusWrapAndCanonical(t *testing.T) {
	// R itself must be rejected as non-canonical.
	rBytes := mustHex32("30644e72e131a029b85045b68181585d2833e84879b9709143e1f593f0000001")
	if IsCanonicalBytes(rBytes[:]) {
		t.Fatal("R must not be canonical")
	}
	if _, ok := FromBytes(rBytes); ok {
		t.Fatal("FromBytes(R) must fail")
	}

	// R - 1 must be accepted and (R - 1) + 1 == 0.
	rMinus1Bytes := mustHex32("30644e72e131a029b85045b68181585d2833e84879b9709143e1f593f0000000")
	if !IsCanonicalBytes(rMinus1Bytes[:]) {
		t.Fatal("R-1 must be canonical")
	}
	rMinus1, ok := FromBytes(rMinus1Bytes)
	if !ok {
		t.Fatal("FromBytes(R-1) failed")
	}
	if !Add(rMinus1, One()).IsZero() {
		t.Fatal("(R - 1) + 1 != 0")
	}
	if !Equal(Sub(Zero(), One()), rMinus1) {
		t.Fatal("0 - 1 != R - 1")
	}

	// (R - 1) * (R - 1) == (-1)*(-1) == 1
	if !Equal(Mul(rMinus1, rMinus1), One()) {
		t.Fatal("(-1) * (-1) != 1")
	}

	// Round-trip ToBytes
	if rMinus1.ToBytes() != rMinus1Bytes {
		t.Fatal("ToBytes round-trip mismatch for R-1")
	}
}
