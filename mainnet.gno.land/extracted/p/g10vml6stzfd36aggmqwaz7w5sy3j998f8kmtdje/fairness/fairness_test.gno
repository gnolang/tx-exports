package fairness

import (
	"crypto/sha256"
	"strings"
	"testing"
)

func seedOf(b byte) []byte {
	s := make([]byte, SeedSize)
	for i := range s {
		s[i] = b
	}
	return s
}

func TestVerifyCommit(t *testing.T) {
	seed := seedOf(7)
	c := Commit(seed)
	if !VerifyCommit(seed, c) {
		t.Fatal("valid seed rejected")
	}
	if VerifyCommit(seedOf(8), c) {
		t.Fatal("wrong seed accepted")
	}
	if VerifyCommit(seed[:31], c) {
		t.Fatal("short seed accepted")
	}
	if VerifyCommit(append(seedOf(7), 0), c) {
		t.Fatal("long seed accepted")
	}
}

func TestVerifyChainLink(t *testing.T) {
	s2 := seedOf(2)
	s1 := sha256.Sum256(s2)
	s0 := sha256.Sum256(s1[:])
	if !VerifyChainLink(s1[:], s0) || !VerifyChainLink(s2, s1) {
		t.Fatal("valid links rejected")
	}
	if VerifyChainLink(s2, s0) {
		t.Fatal("out-of-order link accepted")
	}
}

func TestDeriveDeterministicAndInRange(t *testing.T) {
	seed := seedOf(1)
	a := Derive(seed, 42, "g1player", "client", 37)
	b := Derive(seed, 42, "g1player", "client", 37)
	if a != b {
		t.Fatalf("not deterministic: %d != %d", a, b)
	}
	for i := uint64(0); i < 200; i++ {
		if n := Derive(seed, i, "g1player", "client", 37); n >= 37 {
			t.Fatalf("out of range: %d", n)
		}
	}
}

func TestDeriveDependsOnEveryInput(t *testing.T) {
	seed := seedOf(1)
	base := DeriveHash(seed, 1, "g1a", "x")
	variants := [][32]byte{
		DeriveHash(seedOf(2), 1, "g1a", "x"),
		DeriveHash(seed, 2, "g1a", "x"),
		DeriveHash(seed, 1, "g1b", "x"),
		DeriveHash(seed, 1, "g1a", "y"),
		// Moving bytes between player and clientSeed must change the hash:
		// the length prefix keeps the encoding unambiguous.
		DeriveHash(seed, 1, "g1", "ax"),
	}
	for i, v := range variants {
		if equal32(base, v) {
			t.Fatalf("variant %d has the same hash as base", i)
		}
	}
}

func TestDerivePanics(t *testing.T) {
	cases := []func(){
		func() { Derive(seedOf(1)[:31], 1, "p", "c", 37) },
		func() { Derive(seedOf(1), 1, strings.Repeat("p", MaxPlayerLen+1), "c", 37) },
		func() { Derive(seedOf(1), 1, "p", "c", 0) },
	}
	for i, fn := range cases {
		if !panics(fn) {
			t.Fatalf("case %d: expected panic", i)
		}
	}
}

// panics reports whether fn panics. revive() only catches panics that cross
// a realm boundary, so a plain recover is used inside this package.
func panics(fn func()) (did bool) {
	defer func() {
		if recover() != nil {
			did = true
		}
	}()
	fn()
	return false
}

func TestParseHex32(t *testing.T) {
	want := seedOf(0xab)
	got, err := ParseHex32(strings.Repeat("ab", 32))
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if string(got[:]) != string(want) {
		t.Fatal("wrong decode")
	}
	for _, bad := range []string{"", "ab", strings.Repeat("zz", 32), strings.Repeat("ab", 33)} {
		if _, err := ParseHex32(bad); err == nil {
			t.Fatalf("ParseHex32(%q) should fail", bad)
		}
	}
}

func TestSharedVectors(t *testing.T) {
	if len(vectors) == 0 {
		t.Fatal("no shared vectors")
	}
	for i, v := range vectors {
		seed, err := ParseHex32(v.seed)
		if err != nil {
			t.Fatalf("vector %d: bad seed", i)
		}
		if got := Hex(func() []byte { c := Commit(seed[:]); return c[:] }()); got != v.commit {
			t.Fatalf("vector %d: commit %s, want %s", i, got, v.commit)
		}
		h := DeriveHash(seed[:], v.roundID, v.player, v.clientSeed)
		if got := Hex(h[:]); got != v.hash {
			t.Fatalf("vector %d: hash %s, want %s", i, got, v.hash)
		}
		if got := Derive(seed[:], v.roundID, v.player, v.clientSeed, 37); got != v.roulette {
			t.Fatalf("vector %d: roulette %d, want %d", i, got, v.roulette)
		}
		if got := Derive(seed[:], v.roundID, v.player, v.clientSeed, 52); got != v.card {
			t.Fatalf("vector %d: card %d, want %d", i, got, v.card)
		}
	}
}
