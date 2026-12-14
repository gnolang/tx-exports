// Package pagediff compares two rendered realm pages line by line.
//
// Every realm on gno.land renders itself as markdown, so the most honest way
// to show what a transaction changed is the page before and the page after.
// This package is pure: it takes two strings and returns the difference, as
// data or as a markdown "diff" block that gnoweb renders with colors.
//
// Inputs are compared as lines. CRLF is treated as LF and one trailing
// newline is ignored, so a page that differs only in line endings is not
// reported as changed.
//
// We keep this line diff instead of using gno.land/p/onbloc/diff/v0 (which
// exists on chain): that package is a character-level Myers diff. On pages of
// tens of kilobytes it produces thousands of tiny edits, has no bound on the
// work or memory it uses, and has no markdown output. Page diffs want lines,
// a hard cap, and a fenced block that a page cannot break out of.
package pagediff

import (
	"strconv"
	"strings"
	"unicode/utf8"
)

// MaxCells bounds the work: above it, Diff reports every line as replaced
// instead of searching for the smallest change. (n+1)*(m+1) is the size of
// the LCS table for n and m changed lines.
const MaxCells = 250000

// MaxLineLen caps how much of one line Markdown prints. A single minified
// line can be megabytes; the cap keeps a note small enough to post on chain.
// Diff itself keeps the whole line.
const MaxLineLen = 2000

// Op says what happened to a line.
type Op byte

const (
	Same    Op = ' '
	Added   Op = '+'
	Removed Op = '-'
)

// Line is one line of a diff.
type Line struct {
	Op   Op
	Text string
}

// Diff returns the line diff from a to b. Equal inputs, and inputs that
// differ only in CRLF line endings or one trailing newline, give nil.
func Diff(a, b string) []Line {
	if a == b {
		return nil
	}
	x, y := split(a), split(b)
	pre := 0
	for pre < len(x) && pre < len(y) && x[pre] == y[pre] {
		pre++
	}
	suf := 0
	for suf < len(x)-pre && suf < len(y)-pre && x[len(x)-1-suf] == y[len(y)-1-suf] {
		suf++
	}
	var out []Line
	for _, l := range x[:pre] {
		out = append(out, Line{Same, l})
	}
	out = append(out, middle(x[pre:len(x)-suf], y[pre:len(y)-suf])...)
	for _, l := range x[len(x)-suf:] {
		out = append(out, Line{Same, l})
	}
	if unchanged(out) {
		return nil
	}
	return out
}

// split turns a page into lines. CRLF and a lone trailing CR are dropped so
// Windows-encoded pages do not diff against themselves.
func split(s string) []string {
	if s == "" {
		return nil
	}
	s = strings.ReplaceAll(s, "\r\n", "\n")
	s = strings.TrimSuffix(s, "\n")
	lines := strings.Split(s, "\n")
	for i, l := range lines {
		lines[i] = strings.TrimSuffix(l, "\r")
	}
	return lines
}

func middle(x, y []string) []Line {
	n, m := len(x), len(y)
	var out []Line
	if (n+1)*(m+1) > MaxCells {
		for _, l := range x {
			out = append(out, Line{Removed, l})
		}
		for _, l := range y {
			out = append(out, Line{Added, l})
		}
		return out
	}
	t := make([][]int, n+1)
	for i := range t {
		t[i] = make([]int, m+1)
	}
	for i := n - 1; i >= 0; i-- {
		for j := m - 1; j >= 0; j-- {
			if x[i] == y[j] {
				t[i][j] = t[i+1][j+1] + 1
			} else if t[i+1][j] >= t[i][j+1] {
				t[i][j] = t[i+1][j]
			} else {
				t[i][j] = t[i][j+1]
			}
		}
	}
	i, j := 0, 0
	for i < n && j < m {
		if x[i] == y[j] {
			out = append(out, Line{Same, x[i]})
			i++
			j++
		} else if t[i+1][j] >= t[i][j+1] {
			out = append(out, Line{Removed, x[i]})
			i++
		} else {
			out = append(out, Line{Added, y[j]})
			j++
		}
	}
	for ; i < n; i++ {
		out = append(out, Line{Removed, x[i]})
	}
	for ; j < m; j++ {
		out = append(out, Line{Added, y[j]})
	}
	return out
}

// Counts returns how many lines were added and removed.
func Counts(d []Line) (added, removed int) {
	for _, l := range d {
		switch l.Op {
		case Added:
			added++
		case Removed:
			removed++
		}
	}
	return
}

// unchanged reports whether d contains only unchanged lines.
func unchanged(d []Line) bool {
	add, rem := Counts(d)
	return add == 0 && rem == 0
}

// Markdown renders d as a fenced diff block, keeping context lines of
// unchanged text around each change. Fences inside page text are escaped so
// a page cannot break out of the block. If nothing changed it returns "",
// because an empty diff block is noise. Negative context counts as 0.
func Markdown(d []Line, context int) string {
	if context < 0 {
		context = 0
	}
	if unchanged(d) {
		return ""
	}
	keep := make([]bool, len(d))
	for i, l := range d {
		if l.Op == Same {
			continue
		}
		for k := i - context; k <= i+context; k++ {
			if k >= 0 && k < len(d) {
				keep[k] = true
			}
		}
	}
	var b strings.Builder
	b.WriteString("```diff\n")
	gap := false
	wrote := false
	for i, l := range d {
		if !keep[i] {
			gap = true
			continue
		}
		if gap && wrote {
			b.WriteString("@@\n")
		}
		gap = false
		wrote = true
		b.WriteByte(byte(l.Op))
		b.WriteByte(' ')
		b.WriteString(escapeFence(clip(l.Text)))
		b.WriteByte('\n')
	}
	b.WriteString("```\n")
	return b.String()
}

// clip shortens one very long line for display and says how long it was.
// It does not split a UTF-8 sequence.
func clip(s string) string {
	if len(s) <= MaxLineLen {
		return s
	}
	cut := MaxLineLen
	for cut > 0 && !utf8.RuneStart(s[cut]) {
		cut--
	}
	return s[:cut] + " … (" + strconv.Itoa(len(s)) + " bytes)"
}

// escapeFence keeps page text from opening or closing the diff block.
func escapeFence(s string) string {
	return strings.ReplaceAll(s, "```", "` ` `")
}
