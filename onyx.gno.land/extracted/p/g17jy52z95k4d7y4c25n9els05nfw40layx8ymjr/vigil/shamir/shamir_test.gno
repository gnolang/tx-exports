package shamir

import (
	"bytes"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

func testSeed() []byte {
	return []byte("0123456789abcdef0123456789abcdef-vigil-entropy")
}

func TestGF256FieldAxiomsAndAllInverses(t *testing.T) {
	// Every non-zero element a in GF(2^8) must satisfy a * inv(a) == 1.
	for a := 1; a <= 255; a++ {
		inv := gfInv(byte(a))
		uassert.Equal(t, byte(1), gfMul(byte(a), inv))
		uassert.Equal(t, byte(1), gfDiv(byte(a), byte(a)))
	}
	// Known AES GF(2^8) test vector: 0x57 * 0x83 == 0xC1
	uassert.Equal(t, byte(0xC1), gfMul(0x57, 0x83))
	uassert.Equal(t, byte(0x57), gfDiv(0xC1, 0x83))
}

func TestSplitAndCombineAllSubsets2Of3(t *testing.T) {
	secret := []byte("Ledger in Zurich Vault #42 — PIN 918273 — gnokey backup in fireproof box")
	shares, err := Split(secret, 2, 3, testSeed())
	uassert.NoError(t, err)
	uassert.Equal(t, 3, len(shares))

	// Every pair (1,2), (1,3), (2,3) reconstructs the exact secret.
	pairs := [][]Share{
		{shares[0], shares[1]},
		{shares[0], shares[2]},
		{shares[1], shares[2]},
		{shares[2], shares[0]}, // reversed order
	}
	for _, subset := range pairs {
		got, cErr := Combine(subset)
		uassert.NoError(t, cErr)
		uassert.True(t, bytes.Equal(secret, got))
	}

	// Single share alone cannot reconstruct.
	_, err = Combine([]Share{shares[0]})
	uassert.Error(t, err)
}

func TestSplitAndCombine3Of5And8Of8(t *testing.T) {
	secret := []byte("DAO Treasury Emergency Recovery Seed — Quorum 3-of-5")
	shares, err := Split(secret, 3, 5, testSeed())
	uassert.NoError(t, err)

	// Any 3 shares succeed
	got, err := Combine([]Share{shares[0], shares[2], shares[4]})
	uassert.NoError(t, err)
	uassert.True(t, bytes.Equal(secret, got))

	// Any 2 shares produce wrong plaintext (strictly different from secret)
	wrong, err := Combine([]Share{shares[0], shares[1]})
	uassert.NoError(t, err)
	uassert.False(t, bytes.Equal(secret, wrong))

	// Max 8-heir quorum: 5-of-8
	shares8, err := Split(secret, 5, 8, testSeed())
	uassert.NoError(t, err)
	got8, err := Combine([]Share{shares8[1], shares8[3], shares8[4], shares8[6], shares8[7]})
	uassert.NoError(t, err)
	uassert.True(t, bytes.Equal(secret, got8))
}

func TestEncodeDecodeAndValidationGuards(t *testing.T) {
	secret := []byte("hello vigil")
	shares, err := Split(secret, 2, 3, testSeed())
	uassert.NoError(t, err)

	enc0 := EncodeShare(shares[0])
	enc2 := EncodeShare(shares[2])
	dec0, err := DecodeShare(enc0)
	uassert.NoError(t, err)
	dec2, err := DecodeShare(enc2)
	uassert.NoError(t, err)

	recovered, err := Combine([]Share{dec0, dec2})
	uassert.NoError(t, err)
	uassert.True(t, bytes.Equal(secret, recovered))

	// Reject duplicate index
	_, err = Combine([]Share{dec0, dec0})
	uassert.Error(t, err)

	// Reject index 0
	_, err = Combine([]Share{{Index: 0, Data: dec0.Data}, dec2})
	uassert.Error(t, err)

	// Reject short seed & invalid threshold
	_, err = Split(secret, 2, 3, []byte("short"))
	uassert.Error(t, err)
	_, err = Split(secret, 4, 3, testSeed())
	uassert.Error(t, err)
	_, err = DecodeShare("bad:format")
	uassert.Error(t, err)
}
