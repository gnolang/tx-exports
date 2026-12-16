package lorekeeper

import (
	"strings"
	"unicode/utf8"
)

// formTags are the gnoweb tags that build transaction forms and buttons.
//
// Page text is written by anyone. Before it is displayed, renderBody passes
// it through the chain's own sanitizer, p/nt/markdown/sanitize (BlockRich),
// which escapes the gno-* tags that open a block, closes open code fences
// and escapes link references. It leaves the lines of fenced code as they
// are. Where a fence is open is a question that a line-by-line reader and
// goldmark do not always answer alike (a fence in a list item ends with the
// item; a fence line inside a raw HTML block is no fence: gnolang/gno#6300,
// still open on gno 1.9.0), and this realm does not rest on the answer.
// finishBody does three things to the result, line by line.
//
// It lets no line start with the one kind of tag that can make a reader
// sign a transaction: gnoweb only opens a form when <gno-form is the first
// thing on its source line (gnoweb/markdown/ext_forms.go,
// tagStartsSourceLine), so a form tag that starts a line is neutralized,
// inside code or not.
//
// It lets a line start with another gno-* tag (columns, details, frame,
// foreign: they draw, they cannot sign) only inside a fence that is sure to
// be one for goldmark too: see markSure. Anywhere else such a tag could open
// a block that swallows what the wiki prints under the page.
//
// And it makes inline code readable again. The sanitizer puts a backslash
// before every "[" and "]" outside fenced code, so that page text cannot use
// a link reference a realm defines. Inside inline code a backslash is shown
// as typed, and a wiki about Gno is full of `[]string` and `m[key]`. Where
// taking those backslashes out gives back an inline code span the author
// wrote, they are taken out. Brackets inside inline code link to nothing, so
// this changes what readers see, not what the text can do.
//
// The exact source of a page stays in its /raw view.
var formTags = []string{"gno-form", "gno-input", "gno-textarea", "gno-select", "gno-button"}

// Scanning a body.
//
// Every byte a loop reads costs gas, and how the loop is written decides how
// much. Measured with gno 1.8 and 1.9 on a 14 KB page: strings.IndexByte,
// strings.Index and an index loop ("for i := 0; i < len(s); i++") each cost
// about 62M gas for one pass, strings.Split twice that, and
// "for i, c := range s" with one comparison 12M. So a whole body is only
// walked by scanLines, once per use, with as few comparisons per byte as it
// can; the strings functions are kept for single lines.
const (
	markOpen  = 1 << iota // the line holds "["
	markLink              // the line holds "[["
	markClose             // the line holds "]"
	markSlash             // the line holds a backslash
	markTick              // the line holds a backtick
	markTag               // after blanks, the line starts with "<"
	markHead              // after blanks, the line starts with "#"
	markCode              // the line is inside fenced code (see scanLines)
	markSure              // that fence is one for goldmark too (see scanLines)
)

// scanLines walks body once. It calls fn with the bounds and the marks of
// every line outside fenced code that has a mark in want, or of every such
// line if want is 0, until fn returns false. A line inside fenced code is
// reported only if it has markTag and want asks for it; it then has markCode
// too.
//
// The fence tracking is an approximation of goldmark's: it decides where
// [[links]] are resolved and which headings count. Only markSure says what
// is safe to display: the line is in a fence whose opening line is indented
// by at most one space, so it is in no list item (their text starts at
// column 2 or later), and no line since the last blank line starts with "<",
// so it is in no raw HTML block (those of CommonMark kinds 6 and 7 end at a
// blank line; the sanitizer escapes the kinds that do not). A block quote
// needs its ">" on the line, which then opens no fence here.
func scanLines(body string, want int, fn func(start, end, marks int) bool) {
	var (
		fence    string // marker of the open fenced block, if any
		sure     bool   // that block is a fence for goldmark too
		html     bool   // a line since the last blank line starts with "<"
		start    int    // where the current line starts
		marks    int
		lastOpen = -2
		stopped  bool
	)
	endLine := func(end int) {
		lead := start
		for lead < end && (body[lead] == ' ' || body[lead] == '\t') {
			lead++
		}
		var first byte
		if lead < end {
			first = body[lead]
		}
		tag := first == '<' || first == '\v' || first == '\f'
		if lead == end {
			html = false
		}
		if fence != "" {
			if first == fence[0] && closesFence(body[lead:end], fence) {
				fence = ""
			} else if tag {
				html = true
				if want&markTag != 0 {
					m := marks | markTag | markCode
					if sure {
						m |= markSure
					}
					stopped = !fn(start, end, m)
				}
			}
			return
		}
		if first == '`' || first == '~' {
			if f := opensFence(body[lead:end]); f != "" {
				fence = f
				sure = !html && (lead == start || (lead == start+1 && body[start] == ' '))
				return
			}
		}
		if tag {
			html = true
		}
		if tag {
			marks |= markTag
		} else if first == '#' {
			marks |= markHead
		}
		if want == 0 || marks&want != 0 {
			stopped = !fn(start, end, marks)
		}
	}
	for i, c := range body {
		// Most bytes are lower-case letters: one comparison each.
		if c > '`' {
			continue
		}
		if c < '[' {
			if c == '\n' {
				endLine(i)
				if stopped {
					return
				}
				start, marks = i+1, 0
			}
			continue
		}
		switch c {
		case '[':
			marks |= markOpen
			if lastOpen == i-1 {
				marks |= markLink
			}
			lastOpen = i
		case ']':
			marks |= markClose
		case '\\':
			marks |= markSlash
		case '`':
			marks |= markTick
		}
	}
	endLine(len(body))
}

// finishBody is the last pass over sanitized text: see formTags. typed holds
// the inline code spans of the source that contain a bracket.
func finishBody(s string, typed map[string]bool) string {
	want := markTag
	if len(typed) > 0 {
		want |= markSlash
	}
	var sb strings.Builder
	at, changed := 0, false
	scanLines(s, want, func(start, end, marks int) bool {
		l := s[start:end]
		out := l
		if marks&markCode == 0 && marks&markSlash != 0 && marks&markTick != 0 && len(typed) > 0 {
			out = codeBrackets(out, typed)
		}
		if marks&markTag != 0 {
			out = guardTagStart(out, marks&markSure != 0)
		}
		if out != l {
			sb.WriteString(s[at:start])
			sb.WriteString(out)
			at, changed = end, true
		}
		return true
	})
	if !changed {
		return s
	}
	sb.WriteString(s[at:])
	return sb.String()
}

// codeBrackets gives the inline code spans of line l back the text their
// author typed: a span is replaced by itself without the backslash before
// each "[" and "]" when that is a span of the source. A backslash the author
// typed, as in `\[a-z\]`, is not in the way: then the span as it stands is
// the one in the source, and it is left alone.
func codeBrackets(l string, typed map[string]bool) string {
	spans := codeSpans(l)
	if len(spans) == 0 {
		return l
	}
	var sb strings.Builder
	at := 0
	for _, sp := range spans {
		sb.WriteString(l[at:sp[0]])
		span := l[sp[0]:sp[1]]
		if bare := dropBracketEscapes(span); typed[bare] {
			span = bare
		}
		sb.WriteString(span)
		at = sp[1]
	}
	sb.WriteString(l[at:])
	return sb.String()
}

// dropBracketEscapes removes one backslash before each "[" and "]" of s.
func dropBracketEscapes(s string) string {
	if !strings.Contains(s, "\\[") && !strings.Contains(s, "\\]") {
		return s
	}
	var sb strings.Builder
	for i := 0; i < len(s); i++ {
		if s[i] == '\\' && i+1 < len(s) && (s[i+1] == '[' || s[i+1] == ']') {
			continue
		}
		sb.WriteByte(s[i])
	}
	return sb.String()
}

// noteCodeBrackets records in typed the inline code spans of source line l
// that contain a bracket.
func noteCodeBrackets(l string, typed map[string]bool) {
	for _, sp := range codeSpans(l) {
		if span := l[sp[0]:sp[1]]; strings.IndexByte(span, '[') >= 0 || strings.IndexByte(span, ']') >= 0 {
			typed[span] = true
		}
	}
}

// guardTagStart neutralizes a gnoweb tag that starts line l: a form tag
// always, any other gno-* tag unless the line is in a fence that is sure to
// be one (see formTags).
func guardTagStart(l string, sure bool) string {
	t := strings.TrimLeft(l, " \t\v\f")
	if len(t) == 0 || t[0] != '<' {
		return l
	}
	if !isFormTagAt(t, 0) && (sure || !isGnoTagAt(t, 0)) {
		return l
	}
	return l[:len(l)-len(t)] + "&lt;" + t[1:]
}

// isGnoTagAt reports whether l[i] is "<" opening or closing any gno-* tag.
func isGnoTagAt(l string, i int) bool {
	j := i + 1
	if j < len(l) && l[j] == '/' {
		j++
	}
	return hasPrefixFold(l[j:], "gno-")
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

// isFormTagAt reports whether l[i] is "<" opening or closing a form tag,
// in any letter case. It reads at most a few bytes and allocates nothing, so
// a long run of "<" stays cheap to render.
func isFormTagAt(l string, i int) bool {
	j := i + 1
	if j < len(l) && l[j] == '/' {
		j++
	}
	if j >= len(l) || (l[j] != 'g' && l[j] != 'G') {
		return false
	}
	for _, tag := range formTags {
		if hasPrefixFold(l[j:], tag) {
			return true
		}
	}
	return false
}

// hasPrefixFold is strings.HasPrefix ignoring ASCII case; prefix is lower case.
func hasPrefixFold(s, prefix string) bool {
	if len(s) < len(prefix) {
		return false
	}
	for k := 0; k < len(prefix); k++ {
		c := s[k]
		if 'A' <= c && c <= 'Z' {
			c += 'a' - 'A'
		}
		if c != prefix[k] {
			return false
		}
	}
	return true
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

// extractSection returns the section under heading (case-insensitive). With
// level > 0 only a heading of that level matches, so a "## X" above cannot
// stand in for the "### X" that was asked for.
func extractSection(body, heading string, level0 int) string {
	heading = strings.TrimSpace(strings.TrimLeft(strings.TrimSpace(heading), "#"))
	if body == "" || heading == "" {
		return ""
	}
	from, to, level := -1, len(body), 0
	scanLines(body, markHead, func(start, end, _ int) bool {
		lv, text := headingOf(body[start:end])
		if lv == 0 {
			return true
		}
		if from < 0 {
			if strings.EqualFold(text, heading) && (level0 == 0 || lv == level0) {
				from, level = start, lv
			}
			return true
		}
		if lv <= level {
			to = start
			return false
		}
		return true
	})
	if from < 0 {
		return ""
	}
	return strings.TrimRight(body[from:to], " \t\n")
}

// maxTitle caps the stored title. Every list shows the title of every page
// on it, so an uncapped one would let a few pages with a 16 KB heading push
// the home page past the query gas limit.
const maxTitle = 100

// titleOf returns the first level-1 heading outside code, cut to maxTitle
// bytes, or the slug.
func titleOf(slug, body string) string {
	title := slug
	scanLines(body, markHead, func(start, end, _ int) bool {
		if lv, text := headingOf(body[start:end]); lv == 1 && text != "" {
			title = cutText(text, maxTitle)
			return false
		}
		return true
	})
	return title
}

// cutText cuts s to at most max bytes without splitting a UTF-8 sequence,
// and marks the cut with "…".
func cutText(s string, max int) string {
	if len(s) <= max {
		return s
	}
	s = s[:max]
	// Drop the bytes of a character the cut went through.
	for len(s) > 0 {
		if r, size := utf8.DecodeLastRuneInString(s); r != utf8.RuneError || size > 1 {
			break
		}
		s = s[:len(s)-1]
	}
	return s + "…"
}

// plainLine reduces one line of Markdown to its text, for a list entry: a
// link keeps its label, code and emphasis lose their marks.
func plainLine(s string) string {
	var sb strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c == '`' || c == '*' {
			continue
		}
		if c == '[' {
			// [[target|label]] or [[target]]
			if strings.HasPrefix(s[i:], "[[") {
				if end := strings.Index(s[i:], "]]"); end > 0 {
					inner := s[i+2 : i+end]
					if k := strings.LastIndexByte(inner, '|'); k >= 0 {
						inner = inner[k+1:]
					}
					sb.WriteString(plainLine(inner))
					i += end + 1
					continue
				}
			}
			// [label](url)
			if end := strings.IndexByte(s[i:], ']'); end > 0 && strings.HasPrefix(s[i+end:], "](") {
				if stop := strings.IndexByte(s[i+end:], ')'); stop > 0 {
					sb.WriteString(plainLine(s[i+1 : i+end]))
					i += end + stop
					continue
				}
			}
		}
		sb.WriteByte(c)
	}
	return sb.String()
}

// excerpt returns the first paragraph as plain text, cut to max bytes.
func excerpt(body string, max int) string {
	out := ""
	scanLines(body, 0, func(start, end, _ int) bool {
		t := strings.TrimSpace(body[start:end])
		if t == "" || t[0] == '#' || t[0] == '<' || t[0] == '|' || t[0] == '>' || t[0] == '-' || t[0] == '*' {
			return true
		}
		if len(t) > 4*max {
			t = t[:4*max] // a paragraph can be one 16 KB line
		}
		out = cutText(strings.TrimSpace(plainLine(t)), max)
		return false
	})
	return out
}

// formAttr escapes a value for a double-quoted gnoweb form attribute.
// gnoweb decodes HTML entities and then turns the two-character sequences
// \n and \t into a newline and a tab.
func formAttr(s string) string {
	var sb strings.Builder
	at := 0
	for i, c := range s {
		if c > '>' {
			continue
		}
		var esc string
		switch c {
		case '&':
			esc = "&amp;"
		case '"':
			esc = "&quot;"
		case '<':
			esc = "&lt;"
		case '>':
			esc = "&gt;"
		case '\n':
			esc = "\\n"
		case '\t':
			esc = "\\t"
		default:
			continue
		}
		sb.WriteString(s[at:i])
		sb.WriteString(esc)
		at = i + 1
	}
	if at == 0 {
		return s
	}
	sb.WriteString(s[at:])
	return sb.String()
}

// hasEscapeLookalikes reports whether s contains a literal backslash
// followed by n or t. gnoweb would turn those into a real newline or tab
// when pre-filling the edit form, silently changing the text.
func hasEscapeLookalikes(s string) bool {
	after := -2 // index of the last backslash
	for i, c := range s {
		if c == '\\' {
			after = i
		} else if after == i-1 && (c == 'n' || c == 't') {
			return true
		}
	}
	return false
}

// longestRun returns the longest run of byte c in s.
func longestRun(s string, c byte) int {
	best, run := 0, 0
	for _, r := range s {
		if r != rune(c) {
			if run != 0 {
				run = 0
			}
			continue
		}
		run++
		if run > best {
			best = run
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
