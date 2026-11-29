package seabed

import (
	"crypto/sha256"
	"testing"
)

func vectorCells() []int {
	c := make([]int, Cells)
	for _, i := range []int{0, 1, 2, 3, 20, 21, 22, 26, 27, 28, 40, 41, 44, 45, 48, 49, 60, 62, 64, 66} {
		c[i] = 1
	}
	return c
}

func vectorSalts(seed byte) []Hash {
	out := make([]Hash, Cells)
	for i := range out {
		out[i] = Hash(sha256.Sum256([]byte{seed, byte(i)}))
	}
	return out
}

func TestRootMatchesCrossLanguageVector(t *testing.T) {
	root := BoardRoot(vectorCells(), vectorSalts(1))
	if root.String() != "8ab7b3f47076706dafea77fdc8f17be3a0d5c88ea848b3c3849b9c1d3ff7df48" {
		t.Fatalf("root %s does not match the browser and contract vector", root)
	}
}

func TestEveryCellProofRebuildsRoot(t *testing.T) {
	c, s := vectorCells(), vectorSalts(1)
	root := BoardRoot(c, s)
	for i := 0; i < Cells; i++ {
		if !Verify(root, i, c[i], s[i], Proof(c, s, i)) {
			t.Fatalf("cell %d proof rejected", i)
		}
	}
}

func TestLyingAboutACellFails(t *testing.T) {
	c, s := vectorCells(), vectorSalts(1)
	root := BoardRoot(c, s)
	if Verify(root, 0, 0, s[0], Proof(c, s, 0)) {
		t.Fatal("a flipped cell must not verify")
	}
	if Verify(root, 5, c[5], s[6], Proof(c, s, 5)) {
		t.Fatal("a wrong salt must not verify")
	}
	if Verify(root, 4, c[5], s[5], Proof(c, s, 5)) {
		t.Fatal("a proof for another cell must not verify")
	}
}

func TestMalformedInputIsRejected(t *testing.T) {
	c, s := vectorCells(), vectorSalts(1)
	root := BoardRoot(c, s)
	p := Proof(c, s, 3)
	if Verify(root, 100, 0, s[0], p) || Verify(root, -1, 0, s[0], p) {
		t.Fatal("out of board index must not verify")
	}
	if Verify(root, 3, 2, s[3], p) {
		t.Fatal("cell value 2 must not verify")
	}
	if Verify(root, 3, c[3], s[3], p[:6]) {
		t.Fatal("short proof must not verify")
	}
	if _, err := ParseProof("abc"); err != ErrBadProof {
		t.Fatal("short proof hex must fail")
	}
	if _, err := ParseHash("zz"); err != ErrBadHex {
		t.Fatal("bad hex must fail")
	}
}

func TestProofRoundTripsThroughHex(t *testing.T) {
	c, s := vectorCells(), vectorSalts(1)
	root := BoardRoot(c, s)
	p := Proof(c, s, 42)
	joined := ""
	for _, h := range p {
		joined += h.String()
	}
	parsed, err := ParseProof(joined)
	if err != nil {
		t.Fatal(err)
	}
	if !Verify(root, 42, c[42], s[42], parsed) {
		t.Fatal("parsed proof must verify")
	}
}
