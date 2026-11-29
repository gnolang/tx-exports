package groth16

import (
	"encoding/hex"
	"testing"
)

func mustHex(s string) []byte {
	b, err := hex.DecodeString(s)
	if err != nil {
		panic(err)
	}
	return b
}

func TestVerifyRejectsMalformedAndMalleableInputs(t *testing.T) {
	// 1. Nil VK must fail
	if Verify(nil, Proof{}, nil) {
		t.Fatal("nil VK must fail")
	}

	// 2. Mismatched public input count must fail
	vk := &VerifyingKey{
		IC: make([]G1Point, 2),
	}
	if Verify(vk, Proof{}, nil) {
		t.Fatal("mismatched public input length must fail")
	}

	// 3. Non-canonical public input (>= R) must fail before G1Mul
	var nonCanon [32]byte
	copy(nonCanon[:], mustHex("30644e72e131a029b85045b68181585d2833e84879b9709143e1f593f0000001"))
	if Verify(vk, Proof{}, [][32]byte{nonCanon}) {
		t.Fatal("non-canonical scalar >= R must be rejected")
	}

	// 4. ParseProof length check
	if _, ok := ParseProof(make([]byte, 100)); ok {
		t.Fatal("ParseProof must reject invalid length")
	}
	if _, ok := ParseProof(make([]byte, ProofSize)); !ok {
		t.Fatal("ParseProof must accept 256-byte buffer")
	}
}

func TestTrivialIdentityPairingCheck(t *testing.T) {
	// All points at infinity (0, 0) satisfy e(O, O)^4 == 1 in BN254.
	// This verifies that native crypto/bn254 bindings are active in GnoVM.
	vk := &VerifyingKey{
		IC: make([]G1Point, 2),
	}
	var zero [32]byte
	if !Verify(vk, Proof{}, [][32]byte{zero}) {
		t.Fatal("expected identity pairing check to pass (checks bn254 native binding)")
	}
}
