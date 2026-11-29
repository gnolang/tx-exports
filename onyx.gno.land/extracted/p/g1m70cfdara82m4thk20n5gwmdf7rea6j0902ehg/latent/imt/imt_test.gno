package imt

import (
	"testing"

	"gno.land/p/g1m70cfdara82m4thk20n5gwmdf7rea6j0902ehg/latent/field"
	"gno.land/p/g1m70cfdara82m4thk20n5gwmdf7rea6j0902ehg/latent/poseidon"
)

func TestIMTPoseidonInsertAndHistory(t *testing.T) {
	tree := NewPoseidon(2, 3)

	z0 := field.Zero()
	z1 := poseidon.Hash2(z0, z0)
	z2 := poseidon.Hash2(z1, z1)

	if tree.Root() != z2.ToBytes() {
		t.Fatal("empty depth-2 Poseidon root mismatch")
	}

	l0 := field.FromUint64(11)
	idx0, r0 := tree.Insert(l0.ToBytes())
	if idx0 != 0 {
		t.Fatalf("expected index 0, got %d", idx0)
	}
	wantR0 := poseidon.Hash2(poseidon.Hash2(l0, z0), z1).ToBytes()
	if r0 != wantR0 {
		t.Fatal("Poseidon root after leaf 0 mismatch")
	}

	l1 := field.FromUint64(22)
	_, r1 := tree.Insert(l1.ToBytes())
	wantR1 := poseidon.Hash2(poseidon.Hash2(l0, l1), z1).ToBytes()
	if r1 != wantR1 {
		t.Fatal("Poseidon root after leaf 1 mismatch")
	}

	l2 := field.FromUint64(33)
	_, r2 := tree.Insert(l2.ToBytes())
	if tree.IsKnownRoot(z2.ToBytes()) {
		t.Fatal("empty root should have been evicted from history of size 3")
	}
	if !tree.IsKnownRoot(r0) || !tree.IsKnownRoot(r1) || !tree.IsKnownRoot(r2) {
		t.Fatal("recent 3 roots must all be known")
	}
}

func TestIMTSHA256Depth20LowGas(t *testing.T) {
	// Depth 20 supports 1,048,576 leaves and runs cleanly well under Onyx MaxGas.
	tree := NewSHA256(20, 30)

	l0 := field.FromUint64(1001).ToBytes()
	idx0, r0 := tree.Insert(l0)
	if idx0 != 0 {
		t.Fatalf("expected index 0, got %d", idx0)
	}
	if !tree.IsKnownRoot(r0) {
		t.Fatal("inserted root must be known")
	}
	if !field.IsCanonicalBytes(r0[:]) {
		t.Fatal("SHA256Field root must be canonical BN254 Fr")
	}

	l1 := field.FromUint64(1002).ToBytes()
	idx1, r1 := tree.Insert(l1)
	if idx1 != 1 || r1 == r0 {
		t.Fatal("second insert must advance index and root")
	}
	if !tree.IsKnownRoot(r0) || !tree.IsKnownRoot(r1) {
		t.Fatal("both roots must remain in history")
	}
}
