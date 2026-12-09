package plumbline

import (
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
)

// String returns one line per issue, for logs and test failures:
//
//	line 12: error PL005: link uses a script or data scheme: "javascript:x"
func (r Report) String() string {
	if len(r.Issues) == 0 {
		return "no issues"
	}
	var b strings.Builder
	for i, is := range r.Issues {
		if i > 0 {
			b.WriteString("\n")
		}
		if is.Line > 0 {
			b.WriteString("line " + itoa(is.Line))
		} else {
			b.WriteString("document")
		}
		b.WriteString(": " + is.Severity.String() + " " + is.Rule + ": " + is.Message)
	}
	return b.String()
}

// Summary returns a one-line count such as "2 errors, 1 warning, 0 info".
func (r Report) Summary() string {
	return plural(r.Count(Error), "error") + ", " + plural(r.Count(Warning), "warning") + ", " + itoa(r.Count(Info)) + " info"
}

func plural(n int, word string) string {
	if n == 1 {
		return "1 " + word
	}
	return itoa(n) + " " + word + "s"
}

// Markdown renders the issues as a markdown table that is safe to place on a
// realm page, even when the messages quote untrusted text.
func (r Report) Markdown() string {
	if len(r.Issues) == 0 {
		return "No issues found.\n"
	}
	var b strings.Builder
	b.WriteString("| Line | Severity | Rule | Message |\n|---|---|---|---|\n")
	for _, is := range r.Issues {
		line := "-"
		if is.Line > 0 {
			line = itoa(is.Line)
		}
		b.WriteString("| " + line + " | " + is.Severity.String() + " | " + is.Rule + " | " + sanitize.TableCell(is.Message) + " |\n")
	}
	return b.String()
}
