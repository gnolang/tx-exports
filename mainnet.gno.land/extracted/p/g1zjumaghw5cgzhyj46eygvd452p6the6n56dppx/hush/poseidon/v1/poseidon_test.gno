package poseidon

import (
	"encoding/hex"
	"testing"
)

func TestHash2KnownAnswer(t *testing.T) {
	one, two := make([]byte, 32), make([]byte, 32)
	one[31], two[31] = 1, 2
	// circomlibjs poseidon2([1, 2]) = 7853200120776062878684798364095072458815029376092732009249414926327459813530
	got := hex.EncodeToString(Hash2(one, two))
	if got != "115cc0f5e7d690413df64c6b9662e9cf2a3617f2743245519e19607a4417189a" {
		t.Fatalf("got %s", got)
	}
}

func TestIsField(t *testing.T) {
	pm1 := append([]byte{}, p...)
	pm1[31]--
	for _, c := range []struct {
		b    []byte
		want bool
	}{{make([]byte, 32), true}, {pm1, true}, {p, false}, {make([]byte, 31), false}, {make([]byte, 33), false}} {
		if IsField(c.b) != c.want {
			t.Fatalf("IsField(%x) = %v", c.b, !c.want)
		}
	}
}

func TestHash2RejectsNonField(t *testing.T) {
	defer func() {
		if recover() == nil {
			t.Fatal("no panic for an input >= p")
		}
	}()
	Hash2(p, make([]byte, 32))
}

func TestHash2Vectors(t *testing.T) {
	for i, v := range vectors {
		a, _ := hex.DecodeString(v[0])
		b, _ := hex.DecodeString(v[1])
		if got := hex.EncodeToString(Hash2(a, b)); got != v[2] {
			t.Fatalf("vector %d: got %s, want %s", i, got, v[2])
		}
	}
}
