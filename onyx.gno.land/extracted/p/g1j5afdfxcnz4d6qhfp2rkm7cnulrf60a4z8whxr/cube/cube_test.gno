package cube

import "testing"

func TestRMatchesKociemba(t *testing.T) {
	got := ApplySeq(Solved, "R")
	want := "UUFUUFUUFRRRRRRRRRFFDFFDFFDDDBDDBDDBLLLLLLLLLUBBUBBUBB"
	if got != want {
		t.Fatalf("R: got %s", got)
	}
}

func TestSexyMoveOrder6(t *testing.T) {
	s := Solved
	for i := 0; i < 6; i++ {
		s = ApplySeq(s, "R U R' U'")
		if i < 5 && IsSolved(s) {
			t.Fatalf("solved too early at %d", i)
		}
	}
	if !IsSolved(s) {
		t.Fatal("(R U R' U')x6 should be identity")
	}
}

func TestInverseUndoesScramble(t *testing.T) {
	sc := Scramble([]byte("seed"), 25)
	s := Apply(Solved, sc)
	if IsSolved(s) {
		t.Fatal("scramble left cube solved")
	}
	inv := make([]Move, len(sc))
	for i, m := range sc {
		inv[len(sc)-1-i] = Move{Face: m.Face, Turns: 4 - m.Turns}
	}
	if !IsSolved(Apply(s, inv)) {
		t.Fatal("inverse did not solve")
	}
}

func TestScrambleDeterministicAndClean(t *testing.T) {
	a := Join(Scramble([]byte("x"), 25))
	b := Join(Scramble([]byte("x"), 25))
	if a != b {
		t.Fatal("not deterministic")
	}
	if a == Join(Scramble([]byte("y"), 25)) {
		t.Fatal("different seeds gave same scramble")
	}
	m := MustParse(a)
	if len(m) != 25 {
		t.Fatalf("len %d", len(m))
	}
	for i := 1; i < len(m); i++ {
		if m[i].Face == m[i-1].Face {
			t.Fatal("same face twice")
		}
	}
}

func TestParseErrors(t *testing.T) {
	for _, bad := range []string{"X", "R3", "Rw", "R''"} {
		if _, err := Parse(bad); err == "" {
			t.Fatalf("expected error for %q", bad)
		}
	}
	if Normalize("  R   U'  F2 ") != "R U' F2" {
		t.Fatal("normalize")
	}
}

func TestWholeCubeRotationCountsAsSolved(t *testing.T) {
	// U D' is a slice-free y-ish rotation of two layers; not solved.
	if IsSolved(ApplySeq(Solved, "U D'")) {
		t.Fatal("U D' should not be solved")
	}
}
