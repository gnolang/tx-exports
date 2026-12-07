package linediff

import (
	"strings"
	"testing"
)

func render(ops []Op) string {
	var sb strings.Builder
	for _, op := range ops {
		switch op.Kind {
		case Equal:
			sb.WriteString("=")
		case Insert:
			sb.WriteString("+")
		case Delete:
			sb.WriteString("-")
		}
		sb.WriteString(op.Line)
		sb.WriteString(";")
	}
	return sb.String()
}

func TestLines(t *testing.T) {
	cases := []struct {
		in   string
		want int
	}{
		{"", 0},
		{"a", 1},
		{"a\n", 1},
		{"a\nb", 2},
		{"a\r\nb\r\n", 2},
		{"\n", 1},
	}
	for _, c := range cases {
		if got := len(Lines(c.in)); got != c.want {
			t.Errorf("Lines(%q) = %d lines, want %d", c.in, got, c.want)
		}
	}
}

func TestDiff(t *testing.T) {
	cases := []struct {
		name, a, b, want string
	}{
		{"identical", "a\nb", "a\nb", "=a;=b;"},
		{"empty to text", "", "a\nb", "+a;+b;"},
		{"text to empty", "a\nb", "", "-a;-b;"},
		{"change middle", "a\nb\nc", "a\nX\nc", "=a;-b;+X;=c;"},
		{"insert", "a\nc", "a\nb\nc", "=a;+b;=c;"},
		{"delete", "a\nb\nc", "a\nc", "=a;-b;=c;"},
		{"append", "a", "a\nb", "=a;+b;"},
		{"lcs inside", "x\na\nb\ny", "z\na\nb\nw", "-x;+z;=a;=b;-y;+w;"},
	}
	for _, c := range cases {
		ops, err := Diff(c.a, c.b)
		if err != nil {
			t.Fatalf("%s: %v", c.name, err)
		}
		if got := render(ops); got != c.want {
			t.Errorf("%s: got %s, want %s", c.name, got, c.want)
		}
	}
}

// Applying the diff (keeping Equal and Insert) must rebuild b, and keeping
// Equal and Delete must rebuild a.
func TestDiffReconstructs(t *testing.T) {
	pairs := [][2]string{
		{"one\ntwo\nthree\nfour", "zero\none\nthree\nfour\nfive"},
		{"a\na\na\nb", "a\nb\nb\na"},
		{"# Title\n\ntext\n", "# Title\n\nnew text\n\nmore\n"},
	}
	for _, p := range pairs {
		ops, err := Diff(p[0], p[1])
		if err != nil {
			t.Fatal(err)
		}
		var olds, news []string
		for _, op := range ops {
			if op.Kind != Insert {
				olds = append(olds, op.Line)
			}
			if op.Kind != Delete {
				news = append(news, op.Line)
			}
		}
		if strings.Join(olds, "\n") != strings.Join(Lines(p[0]), "\n") {
			t.Errorf("old side not rebuilt for %q", p[0])
		}
		if strings.Join(news, "\n") != strings.Join(Lines(p[1]), "\n") {
			t.Errorf("new side not rebuilt for %q", p[1])
		}
	}
}

func TestLineNumbers(t *testing.T) {
	ops, _ := Diff("a\nb\nc", "a\nX\nc")
	// =a(1,1) -b(2,0) +X(0,2) =c(3,3)
	want := [][2]int{{1, 1}, {2, 0}, {0, 2}, {3, 3}}
	for i, w := range want {
		if ops[i].OldNo != w[0] || ops[i].NewNo != w[1] {
			t.Errorf("op %d: got (%d,%d), want (%d,%d)", i, ops[i].OldNo, ops[i].NewNo, w[0], w[1])
		}
	}
}

func TestStats(t *testing.T) {
	ops, _ := Diff("a\nb\nc", "a\nX\nY\nc")
	added, removed := Stats(ops)
	if added != 2 || removed != 1 {
		t.Errorf("got +%d -%d, want +2 -1", added, removed)
	}
}

func TestTooLarge(t *testing.T) {
	var a, b []string
	for i := 0; i < MaxLines+1; i++ {
		a = append(a, "a")
		b = append(b, "b")
	}
	if _, err := DiffLines(a, b); err != ErrTooLarge {
		t.Errorf("want ErrTooLarge, got %v", err)
	}
	if _, err := DiffLimit("a\nb\nc", "x\ny\nz", 2); err != ErrTooLarge {
		t.Errorf("DiffLimit: want ErrTooLarge, got %v", err)
	}
	if _, err := DiffLimit("a\nb\nc", "a\ny\nc", 2); err != nil {
		t.Errorf("DiffLimit small change: %v", err)
	}
	// A long page with a one-line change is fine thanks to prefix/suffix trimming.
	long := strings.Repeat("same\n", 2000)
	if _, err := Diff(long+"x", long+"y"); err != nil {
		t.Errorf("long page, small edit: %v", err)
	}
}

// ChangeStats must always agree with the full diff.
func TestChangeStatsMatchesDiff(t *testing.T) {
	pairs := [][2]string{
		{"", ""},
		{"", "a"},
		{"a", ""},
		{"x", "x\ny"},
		{"x\ny", "x"},
		{"x\nfoo", "x\nfoobar"},
		{"foo\nbar", "foo\nbaz\nbar"},
		{"ab", "aXb"},
		{"x\n\ny", "x\ny"},
		{"x\ny", "x\n\ny"},
		{"a\nb\nc", "a\nb\nc"},
		{"same\nline one\nend", "same\nline two\nend"},
		{"a\na\na", "a\na"},
		{"a\nb\na\nb", "b\na\nb\na"},
		{"# T\n\ntext\n", "# T\n\nnew text\n\nmore\n"},
		{"end", "start\nend"},
		{"abc\ndef", "abc\nxdef"},
		{"abc\ndef", "abcx\ndef"},
		{"one\ntwo\n", "one\ntwo"},
	}
	// Deterministic pseudo-random edits on a multi-line text.
	words := []string{"alpha", "beta", "", "gamma", "beta", "delta"}
	seed := 7
	next := func(n int) int {
		seed = (seed*1103515245 + 12345) % 2147483648
		return seed % n
	}
	for k := 0; k < 60; k++ {
		var a []string
		for i := 0; i < 3+next(8); i++ {
			a = append(a, words[next(len(words))])
		}
		b := append([]string(nil), a...)
		for e := 0; e < 1+next(3); e++ {
			i := next(len(b) + 1)
			switch next(3) {
			case 0: // insert
				b = append(b[:i], append([]string{words[next(len(words))] + "x"}, b[i:]...)...)
			case 1: // delete
				if i < len(b) {
					b = append(b[:i], b[i+1:]...)
				}
			default: // change part of a line
				if i < len(b) {
					b[i] = b[i] + "!"
				}
			}
		}
		pairs = append(pairs, [2]string{strings.Join(a, "\n"), strings.Join(b, "\n")})
	}
	for _, p := range pairs {
		ops, err := Diff(p[0], p[1])
		if err != nil {
			t.Fatal(err)
		}
		wantA, wantR := Stats(ops)
		gotA, gotR, err := ChangeStats(p[0], p[1], MaxLines)
		if err != nil {
			t.Fatal(err)
		}
		if gotA != wantA || gotR != wantR {
			t.Errorf("%q -> %q: ChangeStats +%d -%d, Diff +%d -%d", p[0], p[1], gotA, gotR, wantA, wantR)
		}
	}
}

func TestChangeStatsLongPageIsCheap(t *testing.T) {
	long := strings.Repeat("a line of text that does not change\n", 400)
	added, removed, err := ChangeStats(long+"old", long+"new", 10)
	if err != nil || added != 1 || removed != 1 {
		t.Errorf("got +%d -%d %v", added, removed, err)
	}
	if _, _, err := ChangeStats("a\nb\nc", "x\ny\nz", 2); err != ErrTooLarge {
		t.Errorf("want ErrTooLarge, got %v", err)
	}
}

func TestUnified(t *testing.T) {
	ops, _ := Diff("1\n2\n3\n4\n5\n6\n7\n8\n9", "1\n2\n3\n4\nFIVE\n6\n7\n8\n9")
	got := Unified(ops, 1)
	want := "@@ -4 +4 @@\n 4\n-5\n+FIVE\n 6\n"
	if got != want {
		t.Errorf("got %q, want %q", got, want)
	}
	same, _ := Diff("a", "a")
	if Unified(same, 3) != "" {
		t.Error("no changes should render empty")
	}
}

func TestUnifiedTwoHunks(t *testing.T) {
	ops, _ := Diff("a\n1\n2\n3\n4\nb", "A\n1\n2\n3\n4\nB")
	got := Unified(ops, 0)
	want := "@@ -1 +1 @@\n-a\n+A\n@@ -6 +6 @@\n-b\n+B\n"
	if got != want {
		t.Errorf("got %q, want %q", got, want)
	}
}

func TestMarkdownFence(t *testing.T) {
	ops, _ := Diff("x", "```go\ncode\n```")
	md := Markdown(ops, 3)
	if !strings.HasPrefix(md, "````text\n") {
		t.Errorf("fence must be longer than content backticks, got %q", md)
	}
	same, _ := Diff("a", "a")
	if Markdown(same, 3) != "_No changes._\n" {
		t.Error("no-change markdown")
	}
	if got := MarkdownGutter(ops, 0, Plain, "diff"); !strings.HasPrefix(got, "````diff\n@@") {
		t.Errorf("plain diff block, got %q", got)
	}
}

func TestColoredGutter(t *testing.T) {
	ops, _ := Diff("a\nb\nc", "a\nX\nc")
	got := UnifiedGutter(ops, 1, Colored)
	want := "@@ -1 +1 @@\n     a\n🟥 - b\n🟩 + X\n     c\n"
	if got != want {
		t.Errorf("got %q, want %q", got, want)
	}
}
