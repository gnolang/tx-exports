package semaphore

import (
	"strings"
	"testing"
)

func proofOf(t *testing.T, v vector) Proof {
	t.Helper()
	pts, err := ParsePoints(strings.Join(v.points[:], ","))
	if err != nil {
		t.Fatal(err)
	}
	d := func(s string) []byte {
		b, err := Decode32(s)
		if err != nil {
			t.Fatal(err)
		}
		return b
	}
	return Proof{Depth: v.depth, Root: d(v.root), Nullifier: d(v.nullifier), Message: d(v.message), Scope: d(v.scope), Points: pts}
}

func TestValidProofs(t *testing.T) {
	for i, v := range vectors {
		if err := Verify(proofOf(t, v)); err != nil {
			t.Fatalf("vector %d (depth %d): %v", i, v.depth, err)
		}
	}
}

func flip(b []byte) []byte {
	c := append([]byte{}, b...)
	c[31] ^= 1
	return c
}

func TestTamperedProofs(t *testing.T) {
	v := vectors[2]
	cases := map[string]func(p *Proof){
		"message":   func(p *Proof) { p.Message = flip(p.Message) },
		"scope":     func(p *Proof) { p.Scope = flip(p.Scope) },
		"nullifier": func(p *Proof) { p.Nullifier = flip(p.Nullifier) },
		"root":      func(p *Proof) { p.Root = flip(p.Root) },
		"point C":   func(p *Proof) { p.Points[6] = flip(p.Points[6]) },
		"depth":     func(p *Proof) { p.Depth++ },
	}
	for name, change := range cases {
		p := proofOf(t, v)
		change(&p)
		if Verify(p) == nil {
			t.Fatalf("tampered %s accepted", name)
		}
	}
}

func TestBadInputs(t *testing.T) {
	p := proofOf(t, vectors[0])
	p.Depth = 0
	if Verify(p) != ErrDepth {
		t.Fatal("depth 0")
	}
	p = proofOf(t, vectors[0])
	p.Nullifier = r // equal to the field modulus
	if Verify(p) != ErrInput {
		t.Fatal("nullifier >= r")
	}
	p = proofOf(t, vectors[0])
	p.Points[0] = q
	if Verify(p) != ErrInput {
		t.Fatal("coordinate >= q")
	}
	if _, err := ParsePoints("00,11"); err == nil {
		t.Fatal("ParsePoints accepted 2 values")
	}
	if _, err := Decode32("0x1234"); err == nil {
		t.Fatal("Decode32 accepted 2 bytes")
	}
}
