package bureau404

import (
	"strconv"
	"testing"
)

// TestCaseDigitsDeterministic: the same inputs give the same digits, and
// changing the address, the permit or the apply height changes them.
func TestCaseDigitsDeterministic(t *testing.T) {
	d := caseDigits(alice, "grass", 100)
	if d != caseDigits(alice, "grass", 100) {
		t.Fatalf("caseDigits is not deterministic")
	}
	for _, x := range d {
		if x < 0 || x > 9 {
			t.Fatalf("digit out of range: %v", d)
		}
	}
	if d == caseDigits(bob, "grass", 100) {
		t.Fatalf("changing the address must change the digits")
	}
	if d == caseDigits(alice, "opinion", 100) {
		t.Fatalf("changing the permit must change the digits")
	}
	if d == caseDigits(alice, "grass", 101) {
		t.Fatalf("changing the apply height must change the digits")
	}
}

// TestCaseRefFormat: "<prefix>-dddd-dddd" for every permit prefix.
func TestCaseRefFormat(t *testing.T) {
	for i := range permitIDs {
		p := permitByIndex(i)
		d := caseDigits(alice, p.ID, 42)
		ref := caseRef(p, d)
		want := p.LawPrefix + "-"
		for j := 0; j < 8; j++ {
			if j == 4 {
				want += "-"
			}
			want += strconv.Itoa(d[j])
		}
		expectEq(t, "caseRef "+p.ID, want, ref)
		if len(ref) != len(p.LawPrefix)+10 {
			t.Fatalf("bad length: %q", ref)
		}
	}
}

// TestFormsFixedPointAllRows: for every word of Schedule W, the expected
// form's length equals its number, and no other number works.
func TestFormsFixedPointAllRows(t *testing.T) {
	for _, w := range scheduleW {
		if len(w) < 3 {
			t.Fatalf("word %q is shorter than 3 letters", w)
		}
		form := selfReferentialForm(w)
		n := 8 + len(w)
		expectEq(t, "form "+w, "FORM-"+w+"-"+strconv.Itoa(n), form)
		if len(form) != n || n < 10 || n > 99 {
			t.Fatalf("%q has length %d, claims %d", form, len(form), n)
		}
		for k := 0; k < 1000; k++ {
			if k == n {
				continue
			}
			if c := "FORM-" + w + "-" + strconv.Itoa(k); len(c) == k {
				t.Fatalf("second fixed point for %q: %q", w, c)
			}
		}
		if len(form) > MaxAnswerLen {
			t.Fatalf("%q is longer than MaxAnswerLen", form)
		}
	}
}

// TestSchedulesWellFormed: ten distinct rows each, all valid answer shapes.
func TestSchedulesWellFormed(t *testing.T) {
	all := [][scheduleRows]string{scheduleA, scheduleB, scheduleL, scheduleC, scheduleT, scheduleD, scheduleR, scheduleW, scheduleP, scheduleX}
	for n, sched := range all {
		seen := map[string]bool{}
		for _, e := range sched {
			if e == "" || seen[e] || !isAnswerShape(e) {
				t.Fatalf("schedule %d: bad or duplicate entry %q", n, e)
			}
			seen[e] = true
		}
	}
	if opinionTruthDigit != 5 || truthDigitPrinted != 4 || erratumP1Declaration != "MONDAY" {
		t.Fatalf("errata constants changed")
	}
	if !isWinter(12) || !isWinter(1) || !isWinter(2) || isWinter(3) || isWinter(11) {
		t.Fatalf("Definition D-5 broken")
	}
}

// TestLawbookWalkthrough pins the worked example of docs/lawbook.md: the
// test address testutils.TestAddress("alice"), applying for grass at height
// 1,700,000, and bob's answers, which alice may not borrow.
func TestLawbookWalkthrough(t *testing.T) {
	expectEq(t, "alice address", "g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh", alice.String())
	g := permitByIndex(permitGrass)
	d := caseDigits(alice, "grass", 1700000)
	expectEq(t, "alice case", "G-7310-2999", caseRef(g, d))
	winter := caseCtx{Digits: d, Attempt: 1, Height: 1700100, Month: 12}
	summer := caseCtx{Digits: d, Attempt: 1, Height: 1700100, Month: 7}
	expectEq(t, "winter", ReasonApproved, evaluateAppeal(g, winter, "FORM-FOG-8", "UNDER-SKY", poolView()))
	expectEq(t, "summer", ReasonApproved, evaluateAppeal(g, summer, "FORM-1-OF-1", "UNDER-SKY", poolView()))
	expectEq(t, "schedule A in winter", ReasonSupersededForm, evaluateAppeal(g, winter, "FORM-1-OF-1", "UNDER-SKY", poolView()))
	expectEq(t, "first row of L", ReasonWrongDeclaration, evaluateAppeal(g, winter, "FORM-FOG-8", "OUTDOORS", poolView()))

	expectEq(t, "bob address", "g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu", bob.String())
	db := caseDigits(bob, "grass", 1700000)
	expectEq(t, "bob case", "G-6470-2479", caseRef(g, db))
	expectEq(t, "bob's form, filed by alice", ReasonBorrowedPaperwork, evaluateAppeal(g, winter, "FORM-DRIZZLE-7", "UNDER-SKY", poolView()))
}
