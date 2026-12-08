package blog

import (
	"strings"

	"chain/markdown"
)

// InlineText escapes a user string for a one-line markdown inline slot
// (heading text, link label, list item). It strips invisible characters and
// folds newlines to spaces before escaping, so the value can never open a new
// block or an HTML tag.
func InlineText(value string) string {
	value = markdown.NormalizeBreaks(value)
	value = markdown.StripBidiAndZeroWidth(value)
	value = strings.ReplaceAll(value, "\n", " ")
	value = strings.ReplaceAll(value, "\t", " ")
	return markdown.EscapeInline(value)
}

// SafeBody escapes a multi-line user markdown body for gnoweb. It keeps
// readable markdown (headings, lists, emphasis, code, https links and images)
// and neutralizes everything that could execute:
//
//   - raw HTML: every '<' and '>' outside fenced code is backslash-escaped
//   - links: only http(s) destinations survive
//   - images: only https destinations survive
//   - reference links, link-reference definitions and footnotes: escaped or
//     dropped, so no label can resolve to a destination we did not check
//   - backticks: code spans are kept verbatim (code renders as text); an
//     unmatched backtick is escaped
//
// Fenced code blocks are tracked with CommonMark's open/close rules so their
// content is preserved verbatim; an unclosed fence is closed at the end.
func SafeBody(body string) string {
	body = markdown.NormalizeBreaks(body)
	body = markdown.StripBidiAndZeroWidth(body)
	body = stripUnsafeControls(body)

	lines := strings.Split(body, "\n")
	var out strings.Builder
	inFence := false
	var fenceChar byte
	fenceLength := 0

	for i := 0; i < len(lines); i++ {
		line := lines[i]
		writeNewline := i < len(lines)-1

		if inFence {
			out.WriteString(line)
			if writeNewline {
				out.WriteByte('\n')
			}
			if closesFence(line, fenceChar, fenceLength) {
				inFence = false
			}
			continue
		}
		if char, length, info, ok := opensFence(line); ok {
			fenceChar = char
			fenceLength = writeFence(&out, char, length, info)
			out.WriteByte('\n')
			inFence = true
			continue
		}
		if isLinkReferenceDefinition(line) {
			continue
		}
		out.WriteString(sanitizeLine(line))
		if writeNewline {
			out.WriteByte('\n')
		}
	}
	if inFence {
		out.WriteByte('\n')
		writeFence(&out, fenceChar, fenceLength, "")
		out.WriteByte('\n')
	}
	return out.String()
}

func stripUnsafeControls(value string) string {
	var b strings.Builder
	for _, r := range value {
		if r == '\n' || r == '\t' {
			b.WriteRune(r)
			continue
		}
		if r < 0x20 || r == 0x7f {
			continue
		}
		b.WriteRune(r)
	}
	return b.String()
}

func opensFence(line string) (byte, int, string, bool) {
	i := 0
	for i < len(line) && i < 3 && line[i] == ' ' {
		i++
	}
	if i >= len(line) {
		return 0, 0, "", false
	}
	char := line[i]
	if char != '`' && char != '~' {
		return 0, 0, "", false
	}
	start := i
	for i < len(line) && line[i] == char {
		i++
	}
	length := i - start
	if length < 3 {
		return 0, 0, "", false
	}
	info := strings.TrimSpace(line[i:])
	// A backtick fence cannot carry backticks in its info string; CommonMark
	// treats such a line as a paragraph. Mirroring that keeps our fence state
	// in sync with the renderer.
	if char == '`' && strings.Contains(info, "`") {
		return 0, 0, "", false
	}
	return char, length, info, true
}

func closesFence(line string, char byte, minimum int) bool {
	i := 0
	for i < len(line) && i < 3 && line[i] == ' ' {
		i++
	}
	if i >= len(line) || line[i] != char {
		return false
	}
	start := i
	for i < len(line) && line[i] == char {
		i++
	}
	if i-start < minimum {
		return false
	}
	for ; i < len(line); i++ {
		if line[i] != ' ' {
			return false
		}
	}
	return true
}

// writeFence emits a normalized opener and returns the emitted fence length.
func writeFence(out *strings.Builder, char byte, length int, info string) int {
	if length < 3 {
		length = 3
	}
	if length > 20 {
		length = 20
	}
	for i := 0; i < length; i++ {
		out.WriteByte(char)
	}
	if language := safeLanguage(info); language != "" {
		out.WriteString(language)
	}
	return length
}

func safeLanguage(info string) string {
	fields := strings.Fields(info)
	if len(fields) == 0 {
		return ""
	}
	language := fields[0]
	var b strings.Builder
	for i := 0; i < len(language) && b.Len() < 20; i++ {
		c := language[i]
		if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '+' {
			b.WriteByte(c)
		}
	}
	return b.String()
}

func isLinkReferenceDefinition(line string) bool {
	i := 0
	for i < len(line) && i < 4 && line[i] == ' ' {
		i++
	}
	if i > 3 || i >= len(line) || line[i] != '[' {
		return false
	}
	for j := i + 1; j < len(line); j++ {
		if line[j] == '\\' {
			j++
			continue
		}
		if line[j] == ']' {
			return j+1 < len(line) && line[j+1] == ':'
		}
	}
	return false
}

func sanitizeLine(line string) string {
	var b strings.Builder
	i := 0
	for i < len(line) {
		c := line[i]
		switch c {
		case '\\':
			b.WriteString(`\\`)
			if i+1 < len(line) {
				b.WriteString(escapeLiteral(line[i+1]))
				i += 2
			} else {
				i++
			}
		case '`':
			run := runLength(line, i, '`')
			if closeAt := findByteRun(line, i+run, '`', run); closeAt >= 0 {
				b.WriteString(line[i : closeAt+run])
				i = closeAt + run
			} else {
				b.WriteString("\\`")
				i++
			}
		case '<':
			b.WriteString(`\<`)
			i++
		case '>':
			b.WriteString(`\>`)
			i++
		case '!':
			if i+1 < len(line) && line[i+1] == '[' {
				if next, rendered, ok := parseInlineLink(line, i+1, true); ok {
					b.WriteByte('!')
					b.WriteString(rendered)
					i = next
					continue
				}
				// A rejected image must not degrade into a link: escape the
				// bracket so "![alt](url)" can never become "!" + [alt](url).
				b.WriteString("!\\[")
				i += 2
				continue
			}
			b.WriteByte('!')
			i++
		case '[':
			if next, rendered, ok := parseInlineLink(line, i, false); ok {
				b.WriteString(rendered)
				i = next
				continue
			}
			b.WriteString(`\[`)
			i++
		case ']':
			b.WriteString(`\]`)
			i++
		default:
			b.WriteByte(c)
			i++
		}
	}
	return b.String()
}

func escapeLiteral(c byte) string {
	if isASCIIPunctuation(c) {
		return "\\" + string(c)
	}
	return string(c)
}

func isASCIIPunctuation(c byte) bool {
	return (c >= '!' && c <= '/') || (c >= ':' && c <= '@') || (c >= '[' && c <= '`') || (c >= '{' && c <= '~')
}

func runLength(value string, start int, c byte) int {
	i := start
	for i < len(value) && value[i] == c {
		i++
	}
	return i - start
}

func findByteRun(value string, start int, c byte, length int) int {
	i := start
	for i < len(value) {
		if value[i] != c {
			i++
			continue
		}
		run := runLength(value, i, c)
		if run == length {
			return i
		}
		i += run
	}
	return -1
}

// parseInlineLink recognizes a simple inline [text](url) or ![alt](url) at
// open. It refuses anything it cannot classify exactly, so the caller escapes
// the bracket instead of trusting a half-parsed destination.
func parseInlineLink(line string, open int, image bool) (int, string, bool) {
	if open >= len(line) || line[open] != '[' {
		return 0, "", false
	}
	depth := 1
	closeAt := -1
	i := open + 1
	for i < len(line) {
		c := line[i]
		if c == '\\' {
			i += 2
			continue
		}
		if c == '`' {
			run := runLength(line, i, '`')
			if end := findByteRun(line, i+run, '`', run); end >= 0 {
				i = end + run
				continue
			}
			i += run
			continue
		}
		if c == '[' {
			depth++
		}
		if c == ']' {
			depth--
			if depth == 0 {
				closeAt = i
				break
			}
		}
		i++
	}
	if closeAt < 0 || closeAt+1 >= len(line) || line[closeAt+1] != '(' {
		return 0, "", false
	}
	start := closeAt + 2
	relative := strings.Index(line[start:], ")")
	if relative < 0 {
		return 0, "", false
	}
	end := start + relative
	destination, ok := SafeLinkURL(line[start:end], image)
	if !ok {
		return 0, "", false
	}
	text := line[open+1 : closeAt]
	return end + 1, "[" + InlineText(text) + "](" + destination + ")", true
}

// SafeLinkURL validates an inline destination and returns its percent-encoded
// form. Links accept http and https; images accept https only. Anything with
// whitespace, control bytes, quotes, angle brackets, backslashes or parentheses
// is rejected so the destination cannot break out of the markdown slot.
func SafeLinkURL(raw string, image bool) (string, bool) {
	if raw == "" {
		return "", false
	}
	lower := strings.ToLower(raw)
	https := strings.HasPrefix(lower, "https://")
	http := strings.HasPrefix(lower, "http://")
	if image {
		if !https {
			return "", false
		}
	} else if !https && !http {
		return "", false
	}
	schemeLength := len("http://")
	if https {
		schemeLength = len("https://")
	}
	if len(raw) <= schemeLength || raw[schemeLength] == '/' {
		return "", false
	}
	for i := 0; i < len(raw); i++ {
		c := raw[i]
		if c <= ' ' || c == 0x7f || c == '"' || c == '\'' || c == '`' || c == '\\' || c == '<' || c == '>' || c == '(' || c == ')' {
			return "", false
		}
	}
	return markdown.PercentEncodeURL(raw), true
}
