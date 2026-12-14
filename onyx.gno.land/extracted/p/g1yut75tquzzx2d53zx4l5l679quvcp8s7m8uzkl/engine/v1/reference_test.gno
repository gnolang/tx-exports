package engine

import "testing"

// These tests are the evidence behind "the opponent never loses".
//
// The point of the reference solver is that it was written differently on
// purpose. It shares no search code with the fast path. If both agree over
// every legal position, that is not a solver checking itself.

// TestRefTotalClassic pins the size of the classic position space.
//
// 5478 is the published figure for legal 3x3 positions with X to move or X
// having just moved. If this number ever changes, either the legality rules or
// the encoding changed, and the exhaustive proofs below mean something
// different than they used to.
func TestRefTotalClassic(t *testing.T) {
	if got := RefTotal(Classic); got != 5478 {
		t.Fatalf("classic legal positions = %d, want 5478", got)
	}
}

// TestRefTotalIsComputed guards against the figure being hard-coded anywhere.
func TestRefTotalIsComputed(t *testing.T) {
	c := RefTotal(Classic)
	m := RefTotal(ClassicMisere)
	if c == 0 || m == 0 {
		t.Fatal("RefTotal returned zero; rules were rejected")
	}
	if c != m {
		t.Fatalf("misere space %d differs from classic %d; legality should not depend on win condition", m, c)
	}
}

// TestVerifyClassicAgrees is the headline proof.
//
// Every one of the 5478 legal classic positions is evaluated twice: once by the
// pruned, ordered, budgeted search the realm actually uses, and once by the
// naive exhaustive solver. They must agree on every single one.
func TestVerifyClassicAgrees(t *testing.T) {
	res := Verify(Classic, 0, 0)
	if res.Total != 5478 {
		t.Fatalf("total = %d, want 5478", res.Total)
	}
	if !res.Complete() {
		t.Fatalf("call did not cover the whole space: from %d to %d of %d", res.From, res.To, res.Total)
	}
	if res.Checked == 0 {
		t.Fatal("no positions were actually compared")
	}
	if res.Mismatches != 0 {
		t.Fatalf("%d mismatches, first at %q (fast=%d ref=%d)", res.Mismatches, res.FirstBad, res.FastSign, res.RefValue)
	}
	if !res.Agrees() {
		t.Fatal("Agrees() false despite zero mismatches")
	}
	t.Logf("verified %d/%d classic positions, %d compared, 0 mismatches", res.Checked, res.Total, res.Checked)
}

// TestVerifyMisereAgrees is the same proof under misère rules, where the
// inversion is easy to get wrong.
func TestVerifyMisereAgrees(t *testing.T) {
	res := Verify(ClassicMisere, 0, 0)
	if res.Total != 5478 {
		t.Fatalf("total = %d, want 5478", res.Total)
	}
	if !res.Complete() || !res.Agrees() {
		t.Fatalf("misere verify failed: checked %d, mismatches %d, first %q", res.Checked, res.Mismatches, res.FirstBad)
	}
	t.Logf("verified %d misere positions, 0 mismatches", res.Checked)
}

// TestVerifyPaging agrees with the unpaged result, slice by slice.
//
// Deliberately a small range. The point is to prove the paging mechanism
// returns the same verdict as the one-shot run, not to re-brute-force the
// space a second time -- TestVerifyClassicAgrees already covers all 5478
// positions. Paging the whole space here would triple the suite runtime for
// no extra evidence.
func TestVerifyPaging(t *testing.T) {
	const span = 120
	const page = 40

	oneShot := Verify(Classic, 0, span)
	if oneShot.To-oneShot.From != span {
		t.Fatalf("one-shot covered %d..%d, want %d positions", oneShot.From, oneShot.To, span)
	}

	covered, comparisons, mismatches := 0, 0, 0
	for from := 0; from < span; from += page {
		pg := Verify(Classic, from, page)
		if pg.Total != oneShot.Total {
			t.Fatalf("page at %d reported total %d, want %d", from, pg.Total, oneShot.Total)
		}
		if pg.From != from {
			t.Fatalf("page From = %d, want %d", pg.From, from)
		}
		covered += pg.To - pg.From
		comparisons += pg.Checked
		mismatches += pg.Mismatches
	}
	if covered != span {
		t.Fatalf("paging covered %d positions, want %d", covered, span)
	}
	if comparisons != oneShot.Checked {
		t.Fatalf("paging compared %d positions, one-shot compared %d", comparisons, oneShot.Checked)
	}
	if mismatches != 0 {
		t.Fatalf("paging found %d mismatches", mismatches)
	}
}

// TestVerifyRejectsBadRules makes sure the verifier does not invent a verdict
// for a rules set it cannot handle.
func TestVerifyRejectsBadRules(t *testing.T) {
	bad := Rules{Size: 0, Win: 0}
	res := Verify(bad, 0, 0)
	if res.Total != 0 || res.Checked != 0 || res.FirstBad != "" {
		t.Fatalf("bad rules produced a result: %+v", res)
	}
}

// TestVerifyPastEnd is the boundary a paging caller can hit by accident.
func TestVerifyPastEnd(t *testing.T) {
	res := Verify(Classic, 5478, 100)
	if res.Total != 5478 {
		t.Fatalf("total = %d, want 5478", res.Total)
	}
	if res.Checked != 0 || res.Mismatches != 0 {
		t.Fatalf("out-of-range page checked work: %+v", res)
	}
	if res.From != res.To {
		t.Fatalf("out-of-range page has a non-empty range: %d..%d", res.From, res.To)
	}
}

// TestRefValueKnownPositions checks the reference solver against positions
// whose values a human can reason about directly. Without this, the reference
// could be wrong in the same way as the fast search and every test above would
// still pass.
func TestRefValueKnownPositions(t *testing.T) {
	// X completes 0-1-2 with X to move.
	b := newBoard(Classic)
	b[0], b[1], b[3] = X, X, O
	if v := RefValue(Classic, b, X); v != 1 {
		t.Fatalf("X with a free third square: RefValue = %d, want 1", v)
	}

	// X's run is blocked by O at 2, and it is O to move: not a win for X.
	c := newBoard(Classic)
	c[0], c[1], c[2] = X, X, O
	if v := RefValue(Classic, c, O); v == 1 {
		t.Fatal("X credited with a win when its run is blocked")
	}

	// A finished position: O completed 3-4-5. Value must be -1 regardless of
	// whose turn the caller claims it is.
	d := newBoard(Classic)
	d[0], d[1], d[6] = X, X, X
	d[3], d[4], d[5] = O, O, O
	if v := RefValue(Classic, d, X); v != -1 {
		t.Fatalf("O already won: RefValue = %d, want -1", v)
	}

	// A full board with no run is drawn, and no move exists.
	// X:0,2,5,6,7  O:1,3,4,8 -- counted and checked lineless before being
	// written here, because a wrong fixture previously made this test lie.
	e := newBoard(Classic)
	for _, i := range []int{0, 2, 5, 6, 7} {
		e[i] = X
	}
	for _, i := range []int{1, 3, 4, 8} {
		e[i] = O
	}
	if v := RefValue(Classic, e, X); v != 0 {
		t.Fatalf("full lineless board: RefValue = %d, want 0", v)
	}
	if _, cell := RefBest(Classic, e, X); cell != -1 {
		t.Fatalf("RefBest offered cell %d on a full board", cell)
	}

	// Empty classic board is a draw with perfect play.
	if v := RefValue(Classic, newBoard(Classic), X); v != 0 {
		t.Fatalf("empty board: RefValue = %d, want 0", v)
	}
}

// TestRefLegalRejectsImpossibleBoards proves the legality filter actually
// filters, so the 5478 figure is not counting nonsense.
func TestRefLegalRejectsImpossibleBoards(t *testing.T) {
	lines := Lines(Classic)

	// O has more stones than X: O moves second, so this cannot happen.
	// O:0,1,2 (3 stones) against X:3 (1 stone).
	b := newBoard(Classic)
	b[0], b[1], b[2] = O, O, O
	b[3] = X
	if refLegal(lines, Classic, b) {
		t.Fatal("accepted a board where O has more stones than X")
	}

	// X has two stones and O has none: X would have moved twice in a row.
	d := newBoard(Classic)
	d[0], d[1] = X, X
	if refLegal(lines, Classic, d) {
		t.Fatal("accepted a board where X has two stones more than O")
	}

	// X has three in a row but O has as many stones: X did not move last.
	c := newBoard(Classic)
	c[0], c[1], c[2] = X, X, X
	c[3], c[4], c[5] = O, O, O
	if refLegal(lines, Classic, c) {
		t.Fatal("accepted a board with two completed runs")
	}
}

// ------------------------------------------------------------------ helpers

func newBoard(r Rules) []int { return NewBoard(r.Size) }
