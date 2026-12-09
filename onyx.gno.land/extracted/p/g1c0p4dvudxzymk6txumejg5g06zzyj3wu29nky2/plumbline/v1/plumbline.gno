package plumbline

import (
	"strings"
)

// Severity says how serious an Issue is.
type Severity int

const (
	// Info is a hint. The page still renders as written.
	Info Severity = iota
	// Warning means part of the page probably does not render as intended.
	Warning
	// Error means the page is broken or unsafe as written.
	Error
)

// String returns "info", "warning" or "error".
func (s Severity) String() string {
	switch s {
	case Info:
		return "info"
	case Warning:
		return "warning"
	case Error:
		return "error"
	}
	return "unknown"
}

// DefaultMaxBytes is the size budget used by DefaultOptions. It is a house
// limit for a single Render result, not a protocol constant. Change it with
// Options.MaxBytes.
const DefaultMaxBytes = 65536

// Options tunes a lint run. The zero value runs every rule with no size
// budget; DefaultOptions adds the default size budget.
type Options struct {
	// MaxBytes is the size budget for the whole document. Zero turns the
	// size rule off.
	MaxBytes int
	// Disabled lists rule IDs (such as "PL015") that are skipped.
	Disabled []string
	// MinSeverity hides issues below this severity.
	MinSeverity Severity
}

// DefaultOptions returns the options most realms want.
func DefaultOptions() Options {
	return Options{MaxBytes: DefaultMaxBytes}
}

// Issue is one finding.
type Issue struct {
	Rule     string   // rule ID, such as "PL005"
	Severity Severity // severity of this finding
	Line     int      // 1-based line number, or 0 for the whole document
	Message  string
}

// Report is the result of Lint.
type Report struct {
	Issues []Issue
	Lines  int // number of lines in the document
	Bytes  int // size of the document in bytes
}

// Count returns how many issues have exactly this severity.
func (r Report) Count(s Severity) int {
	n := 0
	for _, is := range r.Issues {
		if is.Severity == s {
			n++
		}
	}
	return n
}

// OK reports whether the document has no errors.
func (r Report) OK() bool { return r.Count(Error) == 0 }

// Clean reports whether the document has no errors and no warnings.
// Info findings do not count.
func (r Report) Clean() bool {
	return r.Count(Error) == 0 && r.Count(Warning) == 0
}

// HasRule reports whether any issue came from the given rule.
func (r Report) HasRule(id string) bool {
	for _, is := range r.Issues {
		if is.Rule == id {
			return true
		}
	}
	return false
}

type linter struct {
	opts   Options
	issues []Issue

	// fenced code
	inFence   bool
	fenceChar byte
	fenceLen  int
	fenceLine int

	// headings
	lastHeading int
	h1Count     int

	// tables
	prevBody string
	prevLine int
	inTable  bool
	tableCol int

	// gno-* blocks
	colOpen   []int // line numbers of open <gno-columns> tags
	nestDepth int
	nestWarn  bool
}

func (l *linter) add(rule string, sev Severity, line int, msg string) {
	if sev < l.opts.MinSeverity {
		return
	}
	for _, d := range l.opts.Disabled {
		if d == rule {
			return
		}
	}
	l.issues = append(l.issues, Issue{Rule: rule, Severity: sev, Line: line, Message: msg})
}

// Lint checks md and returns a Report. Issues are ordered by line number,
// with whole-document issues first.
func Lint(md string, opts Options) Report {
	l := &linter{opts: opts}
	text := strings.ReplaceAll(md, "\r\n", "\n")
	lines := strings.Split(text, "\n")

	if strings.TrimSpace(md) == "" {
		l.add("PL014", Warning, 0, "the document is empty; gnoweb shows a blank page")
	}
	if opts.MaxBytes > 0 && len(md) > opts.MaxBytes {
		l.add("PL013", Warning, 0, "document is "+itoa(len(md))+" bytes, over the budget of "+itoa(opts.MaxBytes))
	}
	l.checkInvisible(lines)

	for i, raw := range lines {
		l.line(i+1, raw)
	}
	if l.inFence {
		l.add("PL001", Error, l.fenceLine, "code fence opened here is never closed; the rest of the page is shown as code")
	}
	for _, at := range l.colOpen {
		l.add("PL010", Error, at, "<gno-columns> opened here is never closed")
	}

	sortIssues(l.issues)
	return Report{Issues: l.issues, Lines: len(lines), Bytes: len(md)}
}

// sortIssues orders by line, keeping the original order for equal lines.
func sortIssues(a []Issue) {
	for i := 1; i < len(a); i++ {
		x := a[i]
		j := i - 1
		for j >= 0 && a[j].Line > x.Line {
			a[j+1] = a[j]
			j--
		}
		a[j+1] = x
	}
}

func itoa(n int) string {
	if n == 0 {
		return "0"
	}
	neg := n < 0
	if neg {
		n = -n
	}
	var buf [20]byte
	i := len(buf)
	for n > 0 {
		i--
		buf[i] = byte('0' + n%10)
		n /= 10
	}
	if neg {
		i--
		buf[i] = '-'
	}
	return string(buf[i:])
}
