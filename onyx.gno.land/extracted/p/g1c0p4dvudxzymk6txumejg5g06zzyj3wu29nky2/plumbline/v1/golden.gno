package plumbline

import (
	"strings"
)

// TestingT is the part of *testing.T that the helpers need.
type TestingT interface {
	Helper()
	Errorf(format string, args ...any)
}

func pick(opts []Options) Options {
	if len(opts) > 0 {
		return opts[0]
	}
	return DefaultOptions()
}

// AssertNoErrors fails the test if md has any error-level issue.
func AssertNoErrors(t TestingT, md string, opts ...Options) bool {
	t.Helper()
	r := Lint(md, pick(opts))
	if r.OK() {
		return true
	}
	t.Errorf("markdown has %s:\n%s", r.Summary(), r.String())
	return false
}

// AssertClean fails the test if md has any error or warning.
func AssertClean(t TestingT, md string, opts ...Options) bool {
	t.Helper()
	r := Lint(md, pick(opts))
	if r.Clean() {
		return true
	}
	t.Errorf("markdown has %s:\n%s", r.Summary(), r.String())
	return false
}

// AssertGolden fails the test if got differs from want. Line endings and
// trailing blanks are ignored, so editors cannot cause false failures.
func AssertGolden(t TestingT, got, want string) bool {
	t.Helper()
	if d := Diff(want, got); d != "" {
		t.Errorf("render output differs from the golden text:\n%s", d)
		return false
	}
	return true
}

func normalize(s string) []string {
	s = strings.ReplaceAll(s, "\r\n", "\n")
	lines := strings.Split(s, "\n")
	for i, ln := range lines {
		lines[i] = strings.TrimRight(ln, " \t")
	}
	for len(lines) > 0 && lines[len(lines)-1] == "" {
		lines = lines[:len(lines)-1]
	}
	return lines
}

// Diff compares two texts and describes the first difference, or returns ""
// when they match after ignoring line endings and trailing blanks.
func Diff(want, got string) string {
	w, g := normalize(want), normalize(got)
	n := len(w)
	if len(g) < n {
		n = len(g)
	}
	for i := 0; i < n; i++ {
		if w[i] != g[i] {
			return "first difference at line " + itoa(i+1) + ":\n  want: " + excerptLine(w[i]) + "\n  got:  " + excerptLine(g[i]) + countNote(len(w), len(g))
		}
	}
	if len(w) == len(g) {
		return ""
	}
	if len(w) > len(g) {
		return "output ends early at line " + itoa(len(g)) + "; next wanted line: " + excerptLine(w[len(g)]) + countNote(len(w), len(g))
	}
	return "output has extra text from line " + itoa(len(w)+1) + ": " + excerptLine(g[len(w)]) + countNote(len(w), len(g))
}

func countNote(w, g int) string {
	return "\n  (want " + itoa(w) + " lines, got " + itoa(g) + ")"
}

func excerptLine(s string) string {
	if len(s) > 100 {
		s = s[:100] + "..."
	}
	return "\"" + s + "\""
}
