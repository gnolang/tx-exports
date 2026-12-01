package merkle

import (
	"encoding/hex"
	"testing"
)

func TestOrderedProof(t *testing.T) {
	a, b, c, d := Leaf([]byte("a")), Leaf([]byte("b")), Leaf([]byte("c")), Leaf([]byte("d"))
	left := Parent(a, b)
	root := Parent(left, Parent(c, d))
	if hex.EncodeToString(root[:]) != "33376a3bd63e9993708a84ddfe6c28ae58b83505dd1fed711bd924ec5a6239f0" {
		t.Fatal("root does not match the SHA-256 interoperability vector")
	}
	proof := []Digest{d, left}
	if !Verify(root, c, 2, proof) {
		t.Fatal("valid proof did not match")
	}
	if Verify(root, c, 1, proof) || Verify(root, c, 6, proof) ||
		Verify(root, a, 2, proof) || Verify(root, c, 2, []Digest{left, d}) {
		t.Fatal("incorrect position, leaf, or sibling order matched")
	}
	if !Verify(a, a, 0, nil) || Verify(a, a, 1, nil) || Verify(root, a, 0, make([]Digest, 65)) {
		t.Fatal("incorrect proof depth handling")
	}
}

func TestLeafAndBranchSeparation(t *testing.T) {
	left, right := Leaf(nil), Leaf([]byte("test"))
	payload := append(append([]byte{}, left[:]...), right[:]...)
	if Parent(left, right) == Leaf(payload) {
		t.Fatal("leaf and branch hashes used the same domain")
	}
}
