package samego

import "testing"

// gnoV190 is what Gno v1.9.0 answered for every experiment when this file was
// written. If a chain upgrade changes one, this test names it, and the page's
// note for that habit has to be checked again.
var gnoV190 = []struct{ id, gno string }{
	{"map-order", "same order every time: c a b e d"},
	{"map-missing-key", "0 false"},
	{"delete-during-range", "0 left"},
	{"nil-map-write", "panic: runtime error: uninitialized map index"},
	{"map-is-shared", "7"},
	{"nil-slice-append", "true 1"},
	{"append-alias", "2"},
	{"subslice-shares", "9"},
	{"full-slice-expr", "2 9"},
	{"slice-param-append", "1"},
	{"copy-count", "2"},
	{"int8-overflow", "-128"},
	{"uint-underflow", "18446744073709551615"},
	{"shift-wrap", "0"},
	{"int-size", "64 bits"},
	{"int-div-negative", "-3 -1"},
	{"float-to-int", "2 -2"},
	{"float-const-sum", "0.3"},
	{"float-var-sum", "0.30000000000000004"},
	{"float-div-zero", "+Inf"},
	{"nan-equal", "false"},
	{"float-format-round", "1.00"},
	{"parse-hex", "255"},
	{"atoi-error", "strconv.Atoi: parsing \"12a\": invalid syntax"},
	{"divide-by-zero", "panic: runtime error: division by zero"},
	{"index-out-of-range", "panic: runtime error: slice index out of bounds: 5 (len=3)"},
	{"nil-pointer", "panic: runtime error: nil pointer dereference"},
	{"defer-order", "3 2 1"},
	{"defer-arg-eval", "1"},
	{"recover-named-return", "42"},
	{"errors-new-equal", "false"},
	{"errors-is-unwrap", "true, wrapped: not found"},
	{"string-len", "6 bytes, 5 runes"},
	{"range-string", "0 1 3 4 5"},
	{"invalid-utf8", "65533"},
	{"bytes-copy", "hello jello"},
	{"rune-to-string", "☃"},
	{"string-compare", "true true"},
	{"sort-strings", "Apple fig pear"},
	{"to-upper", "STRAßE"},
	{"fields-split", "2 3"},
	{"loop-var-capture", "0 1 2"},
	{"closure-counter", "3"},
	{"method-value", "1"},
	{"pointer-receiver", "2"},
	{"variadic", "6"},
	{"switch-fallthrough", "one two"},
	{"labeled-break", "1"},
	{"nil-interface", "true"},
	{"type-assert-ok", "0 false"},
	{"interface-equal", "true false"},
	{"embedded-method", "4"},
	{"array-copy", "1"},
	{"struct-copy", "1"},
	{"struct-equal", "true"},
	{"struct-map-key", "found"},
	{"iota", "0 10 20"},
	{"sha256", "a5477a787d4a66a0"},
	{"base64", "U2FtZSBHbw=="},
	{"seeded-rand", "769 616"},
	{"time-format", "2026-12-18T01:00:00Z"},
	{"time-zone", "06:30 IST"},
	{"time-now-twice", "second call later: false"},
}

func TestEveryGnoAnswerIsPinned(t *testing.T) {
	got := map[string]string{}
	for _, r := range runAll() {
		got[r.e.id] = r.gno
	}
	if len(got) != len(gnoV190) {
		t.Errorf("%d experiments, %d pinned answers", len(got), len(gnoV190))
	}
	for _, p := range gnoV190 {
		g, ok := got[p.id]
		if !ok {
			t.Errorf("pinned experiment %q no longer exists", p.id)
			continue
		}
		if g != p.gno {
			t.Errorf("%s: Gno now gives %q, pinned %q", p.id, g, p.gno)
		}
	}
}

// Every experiment agrees with real Go unless it has a note, and the count on
// the page is the count of rows that agree.
func TestSameMeansGoAndGnoAgree(t *testing.T) {
	rows := runAll()
	n := 0
	for _, r := range rows {
		if r.same != (r.gno == goResults[r.e.id]) {
			t.Errorf("%s: same=%v but Go %q, Gno %q", r.e.id, r.same, goResults[r.e.id], r.gno)
		}
		if r.same {
			n++
		}
	}
	if n != countSame(rows) {
		t.Errorf("countSame says %d, rows say %d", countSame(rows), n)
	}
}

// Running the experiments twice in one call gives the same answers: the page
// may show them at any moment, so none may depend on an earlier run.
func TestExperimentsAreRepeatable(t *testing.T) {
	a, b := runAll(), runAll()
	for i := range a {
		if a[i].gno != b[i].gno {
			t.Errorf("%s: first run %q, second run %q", a[i].e.id, a[i].gno, b[i].gno)
		}
	}
}
