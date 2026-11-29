package poseidon

import (
	"encoding/hex"
	"testing"

	"gno.land/p/g1m70cfdara82m4thk20n5gwmdf7rea6j0902ehg/latent/field"
)

func TestPoseidonCircomlibVectors(t *testing.T) {
	// Official circomlib / iden3 test vector:
	// Poseidon([1, 2]) = 7853200120776062878684798364095072458815029376092732009249414926327459813530
	//                  = 0x115cc0f5e7d690413df64c6b9662e9cf2a3617f2743245519e19607a4417189a
	h12 := Hash2(field.FromUint64(1), field.FromUint64(2)).ToBytes()
	got12 := hex.EncodeToString(h12[:])
	want12 := "115cc0f5e7d690413df64c6b9662e9cf2a3617f2743245519e19607a4417189a"
	if got12 != want12 {
		t.Fatalf("Poseidon(1, 2) mismatch:\n got: %s\nwant: %s", got12, want12)
	}

	// Official Tornado / Semaphore zero-leaf hash:
	// Poseidon([0, 0]) = 0x2098f5fb9e239eab3ceac3f27b81e481dc3124d55ffed523a839ee8446b64864
	h00 := Hash2(field.Zero(), field.Zero()).ToBytes()
	got00 := hex.EncodeToString(h00[:])
	want00 := "2098f5fb9e239eab3ceac3f27b81e481dc3124d55ffed523a839ee8446b64864"
	if got00 != want00 {
		t.Fatalf("Poseidon(0, 0) mismatch:\n got: %s\nwant: %s", got00, want00)
	}
}

func TestPoseidonBytesValidation(t *testing.T) {
	var zero [32]byte
	out, ok := Hash2Bytes(zero, zero)
	if !ok {
		t.Fatal("Hash2Bytes(0, 0) failed")
	}
	if hex.EncodeToString(out[:]) != "2098f5fb9e239eab3ceac3f27b81e481dc3124d55ffed523a839ee8446b64864" {
		t.Fatal("Hash2Bytes(0, 0) wrong digest")
	}

	// Reject non-canonical input >= R
	nonCanon, _ := hex.DecodeString("30644e72e131a029b85045b68181585d2833e84879b9709143e1f593f0000001")
	var bad [32]byte
	copy(bad[:], nonCanon)
	if _, ok := Hash2Bytes(bad, zero); ok {
		t.Fatal("Hash2Bytes must reject input >= R")
	}
}
