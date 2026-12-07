package wiki

import "strings"

// formTags are the gnoweb tags that build transaction forms. Page content
// is written by anyone, so these are neutralized when a page is displayed:
// otherwise a page could carry a pre-filled form that calls Edit, Revert or
// Lock on someone else's behalf when they sign it. Layout tags such as
// gno-columns are left alone.
//
// Two rules apply, and the first one alone is enough for safety:
//
//  1. gnoweb only opens a form when <gno-form is the first thing on its
//     source line (gnoweb/markdown/ext_forms.go, tagStartsSourceLine). Such
//     a tag is neutralized on every line, inside code blocks too. This does
//     not depend on guessing where goldmark thinks a code block starts or
//     ends, which indentation, lists and HTML blocks make hard to get right.
//  2. Outside code blocks, every form tag outside inline code is
//     neutralized as well, so the page shows them as text.
//
// The exact source of a page stays available unchanged in its /raw view.
var formTags = []string{"gno-form", "gno-input", "gno-textarea", "gno-select"}

// sanitize makes a body safe to render: form tags are neutralized.
func sanitize(body string) string {
	return mapOutsideCode(body, neutralizeLine)
}

// guardFormStart neutralizes a form tag that starts line l. It is applied to
// every line, code included.
func guardFormStart(l string) string {
	t := strings.TrimLeft(l, " \t\v\f")
	if len(t) == 0 || t[0] != '<' || !isFormTagAt(t, 0) {
		return l
	}
	return l[:len(l)-len(t)] + "&lt;" + t[1:]
}

// opensFence returns the fence marker (``` or ~~~ run) if t opens a code block.
func opensFence(t string) string {
	if len(t) < 3 || (t[0] != '`' && t[0] != '~') {
		return ""
	}
	c := t[0]
	n := 0
	for n < len(t) && t[n] == c {
		n++
	}
	if n < 3 {
		return ""
	}
	// A backtick fence's info string may not contain backticks.
	if c == '`' && strings.Contains(t[n:], "`") {
		return ""
	}
	return t[:n]
}

func closesFence(t, fence string) bool {
	if !strings.HasPrefix(t, fence) {
		return false
	}
	return strings.Trim(t, string(fence[0])+" \t") == ""
}

// neutralizeLine escapes "<" of form tags outside inline code spans.
func neutralizeLine(l string) string {
	if !strings.Contains(l, "<") {
		return l
	}
	var sb strings.Builder
	i := 0
	for i < len(l) {
		if l[i] == '`' {
			// Inline code span: copy through the matching run of backticks.
			n := 0
			for i+n < len(l) && l[i+n] == '`' {
				n++
			}
			run := l[i : i+n]
			end := strings.Index(l[i+n:], run)
			if end < 0 {
				sb.WriteString(run)
				i += n
				continue
			}
			sb.WriteString(l[i : i+n+end+n])
			i += n + end + n
			continue
		}
		if l[i] == '<' && isFormTagAt(l, i) {
			sb.WriteString("&lt;")
			i++
			continue
		}
		sb.WriteByte(l[i])
		i++
	}
	return sb.String()
}

func isFormTagAt(l string, i int) bool {
	rest := strings.ToLower(l[i+1:])
	rest = strings.TrimPrefix(rest, "/")
	for _, tag := range formTags {
		if strings.HasPrefix(rest, tag) {
			return true
		}
	}
	return false
}

// headingOf returns the level and text of an ATX heading line, or 0.
func headingOf(line string) (int, string) {
	t := strings.TrimLeft(line, " ")
	if len(line)-len(t) > 3 {
		return 0, ""
	}
	n := 0
	for n < len(t) && t[n] == '#' {
		n++
	}
	if n == 0 || n > 6 {
		return 0, ""
	}
	if n < len(t) && t[n] != ' ' && t[n] != '\t' {
		return 0, ""
	}
	text := strings.TrimSpace(t[n:])
	text = strings.TrimSpace(strings.TrimRight(text, "#"))
	return n, text
}

// extractSection returns the section under heading (case-insensitive).
func extractSection(body, heading string) string {
	heading = strings.TrimSpace(strings.TrimLeft(strings.TrimSpace(heading), "#"))
	if body == "" || heading == "" {
		return ""
	}
	lines := strings.Split(body, "\n")
	var fence string
	start, level := -1, 0
	for i, l := range lines {
		t := strings.TrimLeft(l, " \t")
		if fence != "" {
			if closesFence(t, fence) {
				fence = ""
			}
			continue
		}
		if f := opensFence(t); f != "" {
			fence = f
			continue
		}
		lv, text := headingOf(l)
		if lv == 0 {
			continue
		}
		if start < 0 {
			if strings.EqualFold(text, heading) {
				start, level = i, lv
			}
			continue
		}
		if lv <= level {
			return strings.TrimRight(strings.Join(lines[start:i], "\n"), " \t\n")
		}
	}
	if start < 0 {
		return ""
	}
	return strings.TrimRight(strings.Join(lines[start:], "\n"), " \t\n")
}

// eachLineOutsideCode calls fn for each line outside fenced code, in order,
// until fn returns false. Unlike strings.Split it stops paying for the rest
// of the body as soon as fn is done, which matters because every byte a
// string function scans costs gas.
func eachLineOutsideCode(body string, fn func(l string) bool) {
	var fence string
	for len(body) > 0 {
		l := body
		if i := strings.IndexByte(body, '\n'); i >= 0 {
			l, body = body[:i], body[i+1:]
		} else {
			body = ""
		}
		t := strings.TrimLeft(l, " \t")
		if fence != "" {
			if closesFence(t, fence) {
				fence = ""
			}
			continue
		}
		if f := opensFence(t); f != "" {
			fence = f
			continue
		}
		if !fn(l) {
			return
		}
	}
}

// titleOf returns the first level-1 heading outside code, or the slug.
func titleOf(slug, body string) string {
	title := slug
	eachLineOutsideCode(body, func(l string) bool {
		if lv, text := headingOf(l); lv == 1 && text != "" {
			title = text
			return false
		}
		return true
	})
	return title
}

// excerpt returns the first paragraph of plain text, cut to max bytes.
func excerpt(body string, max int) string {
	out := ""
	eachLineOutsideCode(body, func(l string) bool {
		t := strings.TrimSpace(l)
		if t == "" || t[0] == '#' || t[0] == '<' || t[0] == '|' || t[0] == '>' || t[0] == '-' || t[0] == '*' {
			return true
		}
		if len(t) > max {
			t = t[:max]
			// Do not cut a UTF-8 sequence in half.
			for len(t) > 0 && t[len(t)-1]&0xC0 == 0x80 {
				t = t[:len(t)-1]
			}
			if len(t) > 0 && t[len(t)-1] >= 0xC0 {
				t = t[:len(t)-1]
			}
			t += "…"
		}
		out = t
		return false
	})
	return out
}

// formAttr escapes a value for a double-quoted gnoweb form attribute.
// gnoweb decodes HTML entities and then turns the two-character sequences
// \n and \t into a newline and a tab.
func formAttr(s string) string {
	r := strings.NewReplacer(
		"&", "&amp;",
		"\"", "&quot;",
		"<", "&lt;",
		">", "&gt;",
		"\n", "\\n",
		"\t", "\\t",
	)
	return r.Replace(s)
}

// hasEscapeLookalikes reports whether s contains a literal backslash
// followed by n or t. gnoweb would turn those into a real newline or tab
// when pre-filling the edit form, silently changing the text.
func hasEscapeLookalikes(s string) bool {
	return strings.Contains(s, "\\n") || strings.Contains(s, "\\t")
}

// longestRun returns the longest run of byte c in s.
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

// codeBlock wraps s in a fence longer than any backtick run inside it.
func codeBlock(lang, s string) string {
	n := longestRun(s, '`') + 1
	if n < 3 {
		n = 3
	}
	f := strings.Repeat("`", n)
	return f + lang + "\n" + s + "\n" + f + "\n"
}
