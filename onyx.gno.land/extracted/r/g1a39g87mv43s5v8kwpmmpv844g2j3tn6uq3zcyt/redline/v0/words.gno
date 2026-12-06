package redline

import (
	"strings"

	"gno.land/p/g1a39g87mv43s5v8kwpmmpv844g2j3tn6uq3zcyt/redline/diff"
)

// Word-level redline: the classic legal "redline" view of a change, with
// deleted words struck through and inserted words in bold. It reuses
// diff.Myers on word tokens instead of lines. Changed lines are paired in
// order inside each hunk (k-th deleted line with k-th inserted line);
// unpaired lines are shown wholly struck or wholly bold.

const maxRedlineRows = 60

// redlineList renders the word-level view of hunks as a markdown list,
// one item per changed line ("old → new: text"), at most maxRedlineRows
// items. A list, not a table: a '|' in the text cannot break a list item,
// so lines need only the native inline escape (a table cell would need an
// interpreted scan for '|', ~4,300 gas per byte).
func redlineList(hs []diff.Hunk) string {
	var sb strings.Builder
	rows, more := 0, 0
	row := func(a, b int, text string) {
		if rows >= maxRedlineRows {
			more++
			return
		}
		rows++
		switch {
		case a < 0:
			sb.WriteString("- new " + itoa(b+1) + ": ")
		case b < 0:
			sb.WriteString("- old " + itoa(a+1) + ": ")
		default:
			sb.WriteString("- " + itoa(a+1) + " → " + itoa(b+1) + ": ")
		}
		if text == "" {
			text = "_(empty line)_"
		}
		sb.WriteString(text + "\n")
	}
	for _, h := range hs {
		var dels, inss []diff.Edit
		flush := func() {
			k := 0
			for ; k < len(dels) && k < len(inss); k++ {
				row(dels[k].A, inss[k].B, wordRedline(dels[k].Text, inss[k].Text))
			}
			for _, e := range dels[k:] {
				row(e.A, -1, mark("~~", e.Text))
			}
			for _, e := range inss[k:] {
				row(-1, e.B, mark("**", e.Text))
			}
			dels, inss = nil, nil
		}
		for _, e := range h.Edits {
			switch e.Op {
			case diff.Delete:
				dels = append(dels, e)
			case diff.Insert:
				inss = append(inss, e)
			default:
				flush()
			}
		}
		flush()
	}
	if rows == 0 {
		return ""
	}
	out := "Redline by word (~~deleted~~, **inserted**; old → new line):\n\n" + sb.String()
	if more > 0 {
		out += "\n_" + itoa(more) + " more changed lines: see the diff above._\n"
	}
	return out
}

// wordRedline merges two versions of a line into one markdown string. If
// the lines share less than 40% of their bytes as whole words, the old
// line is struck and the new one bolded side by side instead.
func wordRedline(a, b string) string {
	es := diff.Myers(wordTokens(a), wordTokens(b))
	same := 0
	for _, e := range es {
		if e.Op == diff.Equal {
			same += len(e.Text)
		}
	}
	longer := len(a)
	if len(b) > longer {
		longer = len(b)
	}
	if same*10 < longer*4 {
		return mark("~~", a) + " " + mark("**", b)
	}
	var sb strings.Builder
	var run strings.Builder
	op := diff.Equal
	emit := func() {
		switch op {
		case diff.Equal:
			sb.WriteString(inline(run.String()))
		case diff.Delete:
			sb.WriteString(mark("~~", run.String()))
		case diff.Insert:
			sb.WriteString(mark("**", run.String()))
		}
		run.Reset()
	}
	for _, e := range es {
		if e.Op != op && run.Len() > 0 {
			emit()
		}
		op = e.Op
		run.WriteString(e.Text)
	}
	if run.Len() > 0 {
		emit()
	}
	return sb.String()
}

// mark wraps the non-blank core of s in m ("~~" or "**"), leaving leading
// and trailing spaces outside so the emphasis delimiters stay flanking.
func mark(m, s string) string {
	i, j := 0, len(s)
	for i < j && (s[i] == ' ' || s[i] == '\t') {
		i++
	}
	for j > i && (s[j-1] == ' ' || s[j-1] == '\t') {
		j--
	}
	if i == j {
		return s
	}
	return s[:i] + m + inline(s[i:j]) + m + s[j:]
}

// wordTokens splits a line into maximal runs of word bytes (ASCII letters
// and digits, and every non-ASCII byte, so UTF-8 sequences stay whole)
// and single other bytes (spaces, punctuation).
func wordTokens(s string) []string {
	var out []string
	start := 0
	for i := 0; i < len(s); i++ {
		c := s[i]
		if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c >= 0x80 {
			continue
		}
		if start < i {
			out = append(out, s[start:i])
		}
		out = append(out, s[i:i+1])
		start = i + 1
	}
	if start < len(s) {
		out = append(out, s[start:])
	}
	return out
}
