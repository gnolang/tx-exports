// Package linediff computes line-based differences between two texts and
// renders them as Markdown.
//
// It trims the common prefix and suffix first, then runs a longest common
// subsequence over the changed middle, so a one-line edit in a long page
// costs almost nothing. The middle is capped at MaxLines lines per side to
// keep gas bounded.
package linediff

import (
	"errors"
	"strconv"
	"strings"
)

// Kind is the kind of a diff operation.
type Kind int

const (
	Equal Kind = iota
	Insert
	Delete
)

// Op is one line of a diff.
type Op struct {
	Kind Kind
	Line string
	// OldNo and NewNo are 1-based line numbers; 0 when the line is absent
	// on that side.
	OldNo int
	NewNo int
}

// MaxLines caps the changed region (after trimming the common prefix and
// suffix) on each side.
const MaxLines = 250

// ErrTooLarge is returned when the changed region exceeds MaxLines.
var ErrTooLarge = errors.New("linediff: changed region exceeds " + strconv.Itoa(MaxLines) + " lines")

// Lines splits s into lines. An empty string has no lines, and a single
// trailing newline does not produce an extra empty line.
func Lines(s string) []string {
	if s == "" {
		return nil
	}
	s = strings.ReplaceAll(s, "\r\n", "\n")
	s = strings.TrimSuffix(s, "\n")
	return strings.Split(s, "\n")
}

// Diff returns the operations that turn a into b.
func Diff(a, b string) ([]Op, error) {
	return DiffLines(Lines(a), Lines(b))
}

// DiffLines returns the operations that turn the lines a into the lines b.
func DiffLines(a, b []string) ([]Op, error) {
	return DiffLinesLimit(a, b, MaxLines)
}

// DiffLimit is Diff with a custom cap on the changed region, for callers
// that pay gas in a transaction and want a tighter bound than MaxLines.
func DiffLimit(a, b string, maxLines int) ([]Op, error) {
	return DiffLinesLimit(Lines(a), Lines(b), maxLines)
}

// DiffLinesLimit is DiffLines with a custom cap (at most MaxLines).
func DiffLinesLimit(a, b []string, maxLines int) ([]Op, error) {
	if maxLines > MaxLines || maxLines < 0 {
		maxLines = MaxLines
	}
	// Common prefix.
	pre := 0
	for pre < len(a) && pre < len(b) && a[pre] == b[pre] {
		pre++
	}
	// Common suffix, not overlapping the prefix.
	suf := 0
	for suf < len(a)-pre && suf < len(b)-pre && a[len(a)-1-suf] == b[len(b)-1-suf] {
		suf++
	}

	ma := a[pre : len(a)-suf]
	mb := b[pre : len(b)-suf]
	if len(ma) > maxLines || len(mb) > maxLines {
		return nil, ErrTooLarge
	}

	ops := make([]Op, 0, len(a)+len(b))
	for i := 0; i < pre; i++ {
		ops = append(ops, Op{Kind: Equal, Line: a[i], OldNo: i + 1, NewNo: i + 1})
	}

	ops = appendMiddle(ops, ma, mb, pre)

	for i := 0; i < suf; i++ {
		ai := len(a) - suf + i
		bi := len(b) - suf + i
		ops = append(ops, Op{Kind: Equal, Line: a[ai], OldNo: ai + 1, NewNo: bi + 1})
	}
	return ops, nil
}

// appendMiddle runs an LCS over the changed region. offset is the number of
// lines already consumed on both sides by the common prefix.
func appendMiddle(ops []Op, a, b []string, offset int) []Op {
	n, m := len(a), len(b)
	if n == 0 {
		for j := 0; j < m; j++ {
			ops = append(ops, Op{Kind: Insert, Line: b[j], NewNo: offset + j + 1})
		}
		return ops
	}
	if m == 0 {
		for i := 0; i < n; i++ {
			ops = append(ops, Op{Kind: Delete, Line: a[i], OldNo: offset + i + 1})
		}
		return ops
	}

	// lcs[i][j] = length of the LCS of a[i:] and b[j:].
	lcs := make([][]int, n+1)
	for i := range lcs {
		lcs[i] = make([]int, m+1)
	}
	for i := n - 1; i >= 0; i-- {
		for j := m - 1; j >= 0; j-- {
			if a[i] == b[j] {
				lcs[i][j] = lcs[i+1][j+1] + 1
			} else if lcs[i+1][j] >= lcs[i][j+1] {
				lcs[i][j] = lcs[i+1][j]
			} else {
				lcs[i][j] = lcs[i][j+1]
			}
		}
	}

	i, j := 0, 0
	for i < n && j < m {
		switch {
		case a[i] == b[j]:
			ops = append(ops, Op{Kind: Equal, Line: a[i], OldNo: offset + i + 1, NewNo: offset + j + 1})
			i++
			j++
		case lcs[i+1][j] >= lcs[i][j+1]:
			ops = append(ops, Op{Kind: Delete, Line: a[i], OldNo: offset + i + 1})
			i++
		default:
			ops = append(ops, Op{Kind: Insert, Line: b[j], NewNo: offset + j + 1})
			j++
		}
	}
	for ; i < n; i++ {
		ops = append(ops, Op{Kind: Delete, Line: a[i], OldNo: offset + i + 1})
	}
	for ; j < m; j++ {
		ops = append(ops, Op{Kind: Insert, Line: b[j], NewNo: offset + j + 1})
	}
	return ops
}

// ChangeStats returns how many lines b adds and removes compared with a. The
// result equals Stats of Diff(a, b), but it is far cheaper on long texts:
// the common prefix and suffix are found with whole-string comparisons and
// skipped before any line is split, so a small edit to a long page costs
// little gas. maxLines caps the changed region as in DiffLimit.
func ChangeStats(a, b string, maxLines int) (added, removed int, err error) {
	p := commonPrefix(a, b)
	// Back off to the start of the line holding the first difference.
	p = strings.LastIndexByte(a[:p], '\n') + 1

	s := commonSuffix(a[p:], b[p:])
	// The suffix must start at the beginning of a line in both texts. When it
	// does not, skip to the line after its first newline; the bytes before
	// that newline are then part of the changed line.
	if s > 0 && !(lineStart(a, len(a)-s, p) && lineStart(b, len(b)-s, p)) {
		nl := strings.IndexByte(a[len(a)-s:], '\n')
		if nl < 0 {
			s = 0
		} else {
			s -= nl + 1
		}
	}

	ops, err := DiffLinesLimit(Lines(a[p:len(a)-s]), Lines(b[p:len(b)-s]), maxLines)
	if err != nil {
		return 0, 0, err
	}
	added, removed = Stats(ops)
	return added, removed, nil
}

// commonPrefix returns the length of the longest common prefix of a and b.
// It binary-searches with whole-string comparisons, which the VM runs
// natively, instead of comparing byte by byte in interpreted code.
func commonPrefix(a, b string) int {
	lo, hi := 0, len(a)
	if len(b) < hi {
		hi = len(b)
	}
	for lo < hi {
		mid := (lo + hi + 1) / 2
		if a[:mid] == b[:mid] {
			lo = mid
		} else {
			hi = mid - 1
		}
	}
	return lo
}

// commonSuffix returns the length of the longest common suffix of a and b.
func commonSuffix(a, b string) int {
	lo, hi := 0, len(a)
	if len(b) < hi {
		hi = len(b)
	}
	for lo < hi {
		mid := (lo + hi + 1) / 2
		if a[len(a)-mid:] == b[len(b)-mid:] {
			lo = mid
		} else {
			hi = mid - 1
		}
	}
	return lo
}

// lineStart reports whether position i of s begins a line, treating min as
// the start of the region being compared.
func lineStart(s string, i, min int) bool {
	return i == min || s[i-1] == '\n'
}

// Stats counts inserted and deleted lines.
func Stats(ops []Op) (added, removed int) {
	for _, op := range ops {
		switch op.Kind {
		case Insert:
			added++
		case Delete:
			removed++
		}
	}
	return
}

// Gutter holds the prefix written before each kind of line.
type Gutter struct {
	Equal, Insert, Delete string
}

// Plain is the classic unified-diff gutter.
var Plain = Gutter{Equal: " ", Insert: "+", Delete: "-"}

// Colored marks lines with colored squares, so a diff reads at a glance even
// where no "diff" syntax highlighting is available (gnoweb highlights only a
// few languages).
var Colored = Gutter{Equal: "     ", Insert: "🟩 + ", Delete: "🟥 - "}

// Unified renders ops as unified-diff text ("+", "-", " " prefixes), keeping
// at most context unchanged lines around each change. Hunks are separated by
// "@@ -old +new @@" headers. Returns "" when there are no changes.
func Unified(ops []Op, context int) string {
	return UnifiedGutter(ops, context, Plain)
}

// UnifiedGutter is Unified with custom line prefixes.
func UnifiedGutter(ops []Op, context int, g Gutter) string {
	if context < 0 {
		context = 0
	}
	// Mark which ops to keep.
	keep := make([]bool, len(ops))
	changed := false
	for i, op := range ops {
		if op.Kind == Equal {
			continue
		}
		changed = true
		lo := i - context
		if lo < 0 {
			lo = 0
		}
		hi := i + context
		if hi > len(ops)-1 {
			hi = len(ops) - 1
		}
		for k := lo; k <= hi; k++ {
			keep[k] = true
		}
	}
	if !changed {
		return ""
	}

	var sb strings.Builder
	inHunk := false
	for i, op := range ops {
		if !keep[i] {
			inHunk = false
			continue
		}
		if !inHunk {
			sb.WriteString("@@ -" + strconv.Itoa(hunkLine(ops, i, true)) + " +" + strconv.Itoa(hunkLine(ops, i, false)) + " @@\n")
			inHunk = true
		}
		switch op.Kind {
		case Equal:
			sb.WriteString(g.Equal)
		case Insert:
			sb.WriteString(g.Insert)
		case Delete:
			sb.WriteString(g.Delete)
		}
		sb.WriteString(op.Line)
		sb.WriteString("\n")
	}
	return sb.String()
}

// hunkLine finds the first old (or new) line number at or after index i.
func hunkLine(ops []Op, i int, old bool) int {
	for k := i; k < len(ops); k++ {
		if old && ops[k].OldNo > 0 {
			return ops[k].OldNo
		}
		if !old && ops[k].NewNo > 0 {
			return ops[k].NewNo
		}
	}
	// Only insertions (or deletions) remain: point after the last line seen.
	for k := i - 1; k >= 0; k-- {
		if old && ops[k].OldNo > 0 {
			return ops[k].OldNo + 1
		}
		if !old && ops[k].NewNo > 0 {
			return ops[k].NewNo + 1
		}
	}
	return 1
}

// Markdown renders ops as a fenced code block with the Colored gutter.
// The fence is made longer than any backtick run inside the diff so page
// content can never close it early.
func Markdown(ops []Op, context int) string {
	return MarkdownGutter(ops, context, Colored, "text")
}

// MarkdownGutter renders ops as a fenced code block tagged lang, with the
// given gutter. Use Plain and "diff" for a classic diff block.
func MarkdownGutter(ops []Op, context int, g Gutter, lang string) string {
	body := UnifiedGutter(ops, context, g)
	if body == "" {
		return "_No changes._\n"
	}
	fence := strings.Repeat("`", longestRun(body, '`')+1)
	if len(fence) < 3 {
		fence = "```"
	}
	return fence + lang + "\n" + body + fence + "\n"
}

func longestRun(s string, c byte) int {
	best, cur := 0, 0
	for i := 0; i < len(s); i++ {
		if s[i] == c {
			cur++
			if cur > best {
				best = cur
			}
		} else {
			cur = 0
		}
	}
	return best
}
