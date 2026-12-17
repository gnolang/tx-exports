package fairdraw

import (
	"crypto/sha256"
	"encoding/hex"
	"testing"
)

var testEntries = []string{"alice", "bob", "carol", "dave", "erin", "frank", "grace"}

func testRandomness() [32]byte {
	return sha256.Sum256([]byte("fairdraw test randomness"))
}

// Fixed vector. Cross-checked against an independent Python implementation;
// the off-chain verifier must reproduce it too.
func TestVector(t *testing.T) {
	res := Draw(testRandomness(), "1", testEntries, 3)

	wantSeed := "dcc1922297c026e0478b1e334bdb1e0b5077eaae5d0b3b20f7d06ee465aa1252"
	if got := hex.EncodeToString(res.Seed[:]); got != wantSeed {
		t.Fatalf("seed = %s, want %s", got, wantSeed)
	}
	want := []string{"grace", "dave", "carol", "erin", "bob", "frank", "alice"}
	for i := range want {
		if res.Ordered[i] != want[i] {
			t.Fatalf("ordered[%d] = %s, want %s", i, res.Ordered[i], want[i])
		}
	}
	if len(res.Winners()) != 3 || res.Winners()[0] != "grace" {
		t.Fatalf("bad winners")
	}
	if len(res.Waitlist()) != 4 || res.Waitlist()[0] != "erin" {
		t.Fatalf("bad waitlist")
	}

	h := EntriesHash(testEntries)
	wantHash := "263f40a3434bc5f46dfa767fc8fbb934cc921547d3badecedfcbee89e4f3a08f"
	if got := hex.EncodeToString(h[:]); got != wantHash {
		t.Fatalf("entries hash = %s, want %s", got, wantHash)
	}
}

func TestEntriesHashIsLengthPrefixed(t *testing.T) {
	a := EntriesHash([]string{"ab", "c"})
	b := EntriesHash([]string{"a", "bc"})
	if a == b {
		t.Fatalf("length prefix missing: different lists share a hash")
	}
}

func TestEntriesHashDependsOnOrder(t *testing.T) {
	a := EntriesHash([]string{"a", "b"})
	b := EntriesHash([]string{"b", "a"})
	if a == b {
		t.Fatalf("entry order must change the hash")
	}
}

func TestSeedDependsOnEveryInput(t *testing.T) {
	r := testRandomness()
	h := EntriesHash(testEntries)
	base := Seed(r, "1", h)

	r2 := r
	r2[0] ^= 1
	if Seed(r2, "1", h) == base {
		t.Fatalf("seed ignores randomness")
	}
	if Seed(r, "2", h) == base {
		t.Fatalf("seed ignores round id")
	}
	if Seed(r, "1", EntriesHash(testEntries[1:])) == base {
		t.Fatalf("seed ignores entries")
	}
}

func TestDeterministic(t *testing.T) {
	a := Draw(testRandomness(), "7", testEntries, 2)
	b := Draw(testRandomness(), "7", testEntries, 2)
	for i := range a.Ordered {
		if a.Ordered[i] != b.Ordered[i] {
			t.Fatalf("same inputs gave different orders")
		}
	}
}

func TestOrderIsPermutation(t *testing.T) {
	seed := testRandomness()
	for n := 0; n <= 60; n++ {
		perm := Order(seed, n)
		if len(perm) != n {
			t.Fatalf("n=%d: got %d items", n, len(perm))
		}
		seen := make([]bool, n)
		for _, p := range perm {
			if p < 0 || p >= n || seen[p] {
				t.Fatalf("n=%d: not a permutation", n)
			}
			seen[p] = true
		}
	}
}

func TestBelowStaysInRange(t *testing.T) {
	s := NewStream(testRandomness())
	bounds := []uint64{1, 2, 3, 7, 10, 1000, 1<<63 + 1}
	for _, n := range bounds {
		for i := 0; i < 50; i++ {
			if v := s.Below(n); v >= n {
				t.Fatalf("Below(%d) = %d", n, v)
			}
		}
	}
}

// Each of 4 entries should come first about 1/4 of the time.
// 2000 draws: expected 500, standard deviation about 19, bounds are about 5 sd.
func TestFirstPlaceIsRoughlyUniform(t *testing.T) {
	entries := []string{"a", "b", "c", "d"}
	counts := map[string]int{}
	for i := 0; i < 2000; i++ {
		var r [32]byte
		r[0], r[1] = byte(i>>8), byte(i)
		res := Draw(r, "u", entries, 1)
		counts[res.Ordered[0]]++
	}
	for _, e := range entries {
		if counts[e] < 400 || counts[e] > 600 {
			t.Fatalf("entry %s came first %d times out of 2000", e, counts[e])
		}
	}
}

func TestMoreSlotsThanEntries(t *testing.T) {
	res := Draw(testRandomness(), "1", []string{"x", "y"}, 5)
	if len(res.Winners()) != 2 || len(res.Waitlist()) != 0 {
		t.Fatalf("everyone should win when slots >= entries")
	}
}

func TestEmptyEntries(t *testing.T) {
	res := Draw(testRandomness(), "1", nil, 1)
	if len(res.Ordered) != 0 {
		t.Fatalf("empty list should stay empty")
	}
}
