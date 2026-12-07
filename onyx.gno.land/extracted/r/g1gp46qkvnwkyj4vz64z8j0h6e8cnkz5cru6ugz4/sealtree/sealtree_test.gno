package sealtree

import (
	"strconv"
	"testing"
)

func reset() { leaves = nil }

// seal calls Register with the test realm directly. Deliberately no cross(cur):
// a panic raised inside a cross-realm call is not recoverable by the caller in Gno
// (measured on this toolchain), so the panic tests below could not catch it.
func seal(cur realm, tag, digest string) int { return Register(cur, tag, digest) }

func seed(cur realm) {
	seal(cur, "release-2026-12-01", "6f1a9c0d5b3e8f7a2c4d6e8f0a1b3c5d7e9f1a3b5c7d9e1f3a5b7c9d1e3f5a7b")
	seal(cur, "audit-q4", "1b2c3d4e5f60718293a4b5c6d7e8f90a1b2c3d4e5f60718293a4b5c6d7e8f901")
	seal(cur, "invoice-0042", "9f8e7d6c5b4a39281706f5e4d3c2b1a09f8e7d6c5b4a39281706f5e4d3c2b1a0")
	seal(cur, "terms-v3", "0a1b2c3d4e5f60718293a4b5c6d7e8f90a1b2c3d4e5f60718293a4b5c6d7e8f9")
	seal(cur, "photo-original", "5d5d5d5d1c1c1c1ce8e8e8e82f2f2f2f7a7a7a7a3b3b3b3b9c9c9c9c0d0d0d0d")
}

// TestProofOfEveryLeafVerifies: every sealed document must be provable, and the
// path must stay logarithmic in the set size (5 leaves -> at most 3 steps).
func TestProofOfEveryLeafVerifies(cur realm, t *testing.T) {
	reset()
	seed(cur)
	if Count() != 5 {
		t.Fatalf("Count = %d, want 5", Count())
	}
	r := Root()
	if r == "" {
		t.Fatal("root of a non-empty set is empty")
	}
	for i := 0; i < Count(); i++ {
		tag := TagAt(i)
		dg := DigestOf(tag)
		p := Prove(tag)
		if len(p) == 0 {
			t.Fatalf("no path for %s", tag)
		}
		if len(p) > 3 {
			t.Fatalf("path for %s has %d steps, want <= 3 for 5 leaves", tag, len(p))
		}
		if !VerifyProof(tag, dg, p) {
			t.Fatalf("proof for %s does not verify against the root", tag)
		}
		if foldPath(leafHash(tag, dg), p) != r {
			t.Fatalf("folded path for %s != Root()", tag)
		}
	}
}

// TestTamperedDigestFailsVerification: a proof is only valid for the sealed digest.
// A verifier that ignores the digest argument passes everything.
func TestTamperedDigestFailsVerification(cur realm, t *testing.T) {
	reset()
	seed(cur)
	tag := "audit-q4"
	p := Prove(tag)
	if VerifyProof(tag, "0000000000000000000000000000000000000000000000000000000000000000", p) {
		t.Fatal("a different digest verified against the same path")
	}
	if VerifyProof(tag, DigestOf(tag)+"x", p) {
		t.Fatal("an appended byte verified")
	}
	if !VerifyProof(tag, DigestOf(tag), p) {
		t.Fatal("the sealed digest did not verify (control)")
	}
}

// TestMutatedPathStepFailsVerification: editing a single step of the path must
// break verification, otherwise siblings are not actually committed.
func TestMutatedPathStepFailsVerification(cur realm, t *testing.T) {
	reset()
	seed(cur)
	tag := "release-2026-12-01"
	p := Prove(tag)
	bad := "0000000000000000000000000000000000000000000000000000000000000000"
	for k := 0; k < len(p); k++ {
		m := make([]string, 0, len(p))
		for j := 0; j < len(p); j++ {
			if j != k {
				m = append(m, p[j])
				continue
			}
			if p[j] == stepUp {
				m = append(m, stepRight+bad) // U -> a sibling that is not there
			} else {
				m = append(m, stepRight+bad) // point at a sibling that is not the real one
			}
		}
		if VerifyProof(tag, DigestOf(tag), m) {
			t.Fatalf("a path with step %d replaced still verified", k)
		}
	}
	if len(p) != 3 {
		t.Fatalf("expected 3 steps for a 5-leaf set, got %d", len(p))
	}
}

// TestOrderMatters: swapping two seals must change the root, or the tree commits
// to a set rather than to a sequence.
func TestOrderMatters(cur realm, t *testing.T) {
	reset()
	a, b := "z-a", "z-b"
	da := "aa11"
	db := "bb22"
	seal(cur, a, da)
	seal(cur, b, db)
	r1 := Root()
	reset()
	seal(cur, b, db)
	seal(cur, a, da)
	r2 := Root()
	if r1 == r2 {
		t.Fatal("root is order-independent: two different sequences share one root")
	}
	if r1 == "" || r2 == "" {
		t.Fatal("root empty for a two-leaf set")
	}
}

// TestOddLastNodeIsCarriedNotDuplicated: with an odd number of leaves the last
// node is promoted unchanged. Duplicating it instead makes a 3-leaf set and a
// 4-leaf set (with the duplicate) share one root — the classic forgery.
func TestOddLastNodeIsCarriedNotDuplicated(cur realm, t *testing.T) {
	reset()
	seal(cur, "a", "a1")
	seal(cur, "b", "b2")
	seal(cur, "c", "c3")
	r := Root()
	if r == "" {
		t.Fatal("root empty for a three-leaf set")
	}
	l0 := leafHash("a", "a1")
	l1 := leafHash("b", "b2")
	l2 := leafHash("c", "c3")
	want := combine(combine(l0, l1), l2) // c carried up unchanged
	if r != want {
		t.Fatalf("root = %s, want combine(combine(l0,l1), l2) = %s", r, want)
	}
	dupRoot := combine(combine(l0, l1), combine(l2, l2))
	if r == dupRoot {
		t.Fatal("odd leaf was duplicated: a 4-leaf set would share this root")
	}
	// the promoted node's path must say so, and still verify
	p := Prove("c")
	if len(p) != 2 || p[0] != stepUp {
		t.Fatalf("path for the promoted leaf = %v, want a leading U step", p)
	}
	if !VerifyProof("c", "c3", p) {
		t.Fatal("promoted leaf does not verify")
	}
}

// TestDuplicateTagRejected: sealing a tag twice would make "the proof for tag X"
// ambiguous, so Register must reject it instead of appending a second leaf.
func TestDuplicateTagRejected(cur realm, t *testing.T) {
	reset()
	seal(cur, "dup", "d1")
	r1 := Root()
	func() {
		defer func() {
			if recover() == nil {
				t.Fatal("re-sealing the same tag did not panic")
			}
		}()
		seal(cur, "dup", "d2")
	}()
	if Count() != 1 {
		t.Fatalf("Count = %d after a rejected re-seal, want 1", Count())
	}
	if Root() != r1 {
		t.Fatal("root changed after a rejected re-seal")
	}
	if DigestOf("dup") != "d1" {
		t.Fatalf("DigestOf = %s, want d1", DigestOf("dup"))
	}
}

// TestEmptyFieldsRejected: a seal with no tag or no digest is not a seal.
func TestEmptyFieldsRejected(cur realm, t *testing.T) {
	reset()
	func() {
		defer func() {
			if recover() == nil {
				t.Fatal("empty tag did not panic")
			}
		}()
		seal(cur, "", "d1")
	}()
	func() {
		defer func() {
			if recover() == nil {
				t.Fatal("empty digest did not panic")
			}
		}()
		seal(cur, "t", "")
	}()
	if Count() != 0 {
		t.Fatalf("Count = %d, want 0", Count())
	}
}

// TestUnsealedTagHasNoProof: an unknown tag cannot be proved, and an empty path
// never verifies (otherwise everything would).
func TestUnsealedTagHasNoProof(cur realm, t *testing.T) {
	reset()
	seed(cur)
	if p := Prove("not-sealed"); len(p) != 0 {
		t.Fatalf("path for an unsealed tag = %v, want empty", p)
	}
	if VerifyProof("not-sealed", "d1", []string{}) {
		t.Fatal("an unsealed tag verified with an empty path")
	}
	reset()
	if Root() != "" {
		t.Fatal("root of the empty set is not empty")
	}
	if VerifyProof("anything", "d1", []string{}) {
		t.Fatal("empty set verified a proof")
	}
}

// TestLeafHashIsInjective: shifting text across the tag/digest boundary must
// change the digest of the leaf.
func TestLeafHashIsInjective(cur realm, t *testing.T) {
	pairs := [][2]string{
		{"a|b", "c"},
		{"a", "b|c"},
		{"ab", "c"},
		{"a", "bc"},
		{"", "x"},
		{"x", ""},
	}
	seen := map[string]bool{}
	for _, p := range pairs {
		h := leafHash(p[0], p[1])
		if seen[h] {
			t.Fatalf("collision at tag=%q digest=%q", p[0], p[1])
		}
		seen[h] = true
	}
	if combine("ab", "c") == combine("a", "bc") {
		t.Fatal("combine does not delimit its children")
	}
	if combine("a", "b") == combine("b", "a") {
		t.Fatal("combine ignores child order")
	}
}

// TestRootIsRecomputedFromLeaves: the root must follow the leaves, and a proof
// issued before an append must stop verifying against the new root.
func TestRootIsRecomputedFromLeaves(cur realm, t *testing.T) {
	reset()
	seal(cur, "one", "11")
	seal(cur, "two", "22")
	r2 := Root()
	p := Prove("one")
	if !VerifyProof("one", "11", p) {
		t.Fatal("two-leaf proof does not verify")
	}
	seal(cur, "three", "33")
	r3 := Root()
	if r2 == r3 {
		t.Fatal("root did not change after an append")
	}
	if VerifyProof("one", "11", p) {
		t.Fatal("a stale two-leaf proof verified against the three-leaf root")
	}
	if !VerifyProof("one", "11", Prove("one")) {
		t.Fatal("fresh three-leaf proof for the first leaf does not verify")
	}
	if Count() != 3 || r3 != Root() {
		t.Fatal("Root() is not derived from the current leaves")
	}
}

// TestRenderStatesTheFacts: the page must print the count and root it actually
// holds, and must not claim a proof verifies when it does not.
func TestRenderStatesTheFacts(cur realm, t *testing.T) {
	reset()
	out := Render("")
	if !contains(out, "seals: 0") || !contains(out, "root: (empty set)") {
		t.Fatalf("empty render does not state the facts:\n%s", out)
	}
	seal(cur, "terms-v3", "0a1b")
	out = Render("")
	if !contains(out, "seals: 1") || !contains(out, "root: "+Root()) {
		t.Fatalf("render does not carry count and root:\n%s", out)
	}
	page := Render("terms-v3")
	if !contains(page, "proof verifies against the current root: yes") {
		t.Fatalf("leaf page does not report a verifying proof:\n%s", page)
	}
	if !contains(Render("missing-tag"), "No seal tagged") {
		t.Fatalf("unknown tag page:\n%s", Render("missing-tag"))
	}
}

// TestProofSizeGrowsLogarithmically: doubling the set must add one step, not
// double the path — that is the whole point of a tree.
func TestProofSizeGrowsLogarithmically(cur realm, t *testing.T) {
	reset()
	for i := 1; i <= 4; i++ {
		seal(cur, "n"+strconv.Itoa(i), "d"+strconv.Itoa(i))
	}
	p4 := len(Prove("n1"))
	for i := 5; i <= 8; i++ {
		seal(cur, "n"+strconv.Itoa(i), "d"+strconv.Itoa(i))
	}
	p8 := len(Prove("n1"))
	if p4 != 2 {
		t.Fatalf("4 leaves -> %d steps, want 2", p4)
	}
	if p8 != 3 {
		t.Fatalf("8 leaves -> %d steps, want 3", p8)
	}
	if !VerifyProof("n1", "d1", Prove("n1")) {
		t.Fatal("proof in the 8-leaf set does not verify")
	}
}

func contains(s, sub string) bool {
	for i := 0; i+len(sub) <= len(s); i++ {
		if s[i:i+len(sub)] == sub {
			return true
		}
	}
	return false
}
