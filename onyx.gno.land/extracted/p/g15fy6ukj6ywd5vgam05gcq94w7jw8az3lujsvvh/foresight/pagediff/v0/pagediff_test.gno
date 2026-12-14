package pagediff

import (
	"strconv"
	"strings"
	"testing"
)

func TestEqual(t *testing.T) {
	if Diff("a\nb", "a\nb") != nil {
		t.Fatal("equal pages must give nil")
	}
	if Markdown(nil, 2) != "" {
		t.Fatal("no change must give no block")
	}
}

func TestEmpty(t *testing.T) {
	if d := Diff("", ""); d != nil {
		t.Fatal("two empty pages must give nil")
	}
	d := Diff("", "title\n")
	add, rem := Counts(d)
	if add != 1 || rem != 0 {
		t.Fatalf("empty -> one line: +%d -%d", add, rem)
	}
	d = Diff("title\n", "")
	add, rem = Counts(d)
	if add != 0 || rem != 1 {
		t.Fatalf("one line -> empty: +%d -%d", add, rem)
	}
}

// A page and the same page with one extra final newline are not a change.
func TestTrailingNewline(t *testing.T) {
	if d := Diff("a\nb\n", "a\nb"); d != nil {
		t.Fatalf("trailing newline must not count as a change: %v", d)
	}
}

// CRLF pages must diff against their LF twin as equal, and a real change in
// a CRLF page must not leave a stray \r in the output.
func TestCRLF(t *testing.T) {
	if d := Diff("a\r\nb\r\n", "a\nb\n"); d != nil {
		t.Fatalf("CRLF must not count as a change: %v", d)
	}
	d := Diff("a\r\nold\r\n", "a\r\nnew\r\n")
	add, rem := Counts(d)
	if add != 1 || rem != 1 {
		t.Fatalf("got +%d -%d", add, rem)
	}
	for _, l := range d {
		if strings.Contains(l.Text, "\r") {
			t.Fatalf("stray \\r in %q", l.Text)
		}
	}
}

func TestOneLineChanged(t *testing.T) {
	d := Diff("# V\n- g1abc power 1\n- g1def power 60\n", "# V\n- g1abc power 60\n- g1def power 60\n")
	add, rem := Counts(d)
	if add != 1 || rem != 1 {
		t.Fatalf("got +%d -%d", add, rem)
	}
	md := Markdown(d, 1)
	if !strings.Contains(md, "+ - g1abc power 60") || !strings.Contains(md, "- - g1abc power 1") {
		t.Fatal(md)
	}
}

func TestAppendOnly(t *testing.T) {
	add, rem := Counts(Diff("a\nb\n", "a\nb\nc\n"))
	if add != 1 || rem != 0 {
		t.Fatalf("got +%d -%d", add, rem)
	}
}

func TestFenceEscaped(t *testing.T) {
	md := Markdown(Diff("x", "```\nevil"), 0)
	if strings.Count(md, "```") != 2 {
		t.Fatal("page text must not open or close fences: " + md)
	}
}

// Same input, same output: notes are compared by digest across publishers.
func TestDeterministic(t *testing.T) {
	a := "# Validators\n- g1a power 1\n- g1b power 2\n\nfooter\n"
	b := "# Validators\n- g1a power 60\n- g1c power 2\n\nfooter\n"
	first := Markdown(Diff(a, b), 2)
	for i := 0; i < 5; i++ {
		if got := Markdown(Diff(a, b), 2); got != first {
			t.Fatalf("run %d differs:\n%s\n---\n%s", i, first, got)
		}
	}
	if strings.Count(first, "```") != 2 {
		t.Fatal("one fenced block expected: " + first)
	}
}

// Two changes far apart become two hunks separated by a @@ line.
func TestHunks(t *testing.T) {
	a := "1\n2\n3\n4\n5\n6\n7\n8\n9\n"
	b := "1\nX\n3\n4\n5\n6\n7\n8\nY\n"
	md := Markdown(Diff(a, b), 1)
	if strings.Count(md, "@@") != 1 {
		t.Fatalf("want one hunk separator:\n%s", md)
	}
}

func TestNegativeContext(t *testing.T) {
	md := Markdown(Diff("a", "b"), -5)
	if !strings.Contains(md, "- a") || !strings.Contains(md, "+ b") {
		t.Fatal(md)
	}
}

// One enormous line must not make the note enormous.
func TestLongLineClipped(t *testing.T) {
	long := strings.Repeat("a", MaxLineLen+10)
	md := Markdown(Diff("", long), 0)
	if !strings.Contains(md, "("+strconv.Itoa(len(long))+" bytes)") {
		t.Fatalf("missing byte count: %s", md)
	}
	if len(md) > MaxLineLen+100 {
		t.Fatalf("markdown not clipped: %d bytes", len(md))
	}
}

// Above MaxCells the diff is a full replace instead of an LCS search: still
// correct, just not minimal, and bounded.
func TestHugeFallsBack(t *testing.T) {
	a := strings.Repeat("x\n", 600)
	b := strings.Repeat("y\n", 600)
	add, rem := Counts(Diff(a, b))
	if add != 600 || rem != 600 {
		t.Fatalf("got +%d -%d", add, rem)
	}
}
