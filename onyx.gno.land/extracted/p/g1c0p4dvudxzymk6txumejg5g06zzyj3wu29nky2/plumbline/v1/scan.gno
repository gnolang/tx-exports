package plumbline

import (
	"strconv"
	"strings"
)

// alertTypes are the types gnoweb knows. Any other word becomes an "info"
// alert, which is rarely what the author meant.
var knownAlerts = strings.Join(alertTypes, ", ")

var alertTypes = []string{"note", "tip", "caution", "warning", "success", "info"}

// gnoTags are the gno-* tags gnoweb gives meaning to.
var gnoTags = []string{
	"gno-columns", "gno-columns-sep", "gno-frame", "gno-details", "gno-foreign",
	"gno-form", "gno-input", "gno-select", "gno-textarea", "gno-button", "gno-icon",
}

// dangerousTags are never wanted in a realm page.
var dangerousTags = []string{"script", "iframe", "object", "embed", "style", "link", "meta", "base", "form"}

// maxGnoNesting is gnoweb's cap on nested gno-* blocks.
const maxGnoNesting = 4

func contains(list []string, s string) bool {
	for _, x := range list {
		if x == s {
			return true
		}
	}
	return false
}

// stripQuote removes leading blanks and blockquote markers and returns the
// text that follows, and how many blank columns precede it.
func stripQuote(line string) (body string, indent int, quoted bool) {
	s := line
	for {
		indent = 0
		for len(s) > 0 && (s[0] == ' ' || s[0] == '\t') {
			if s[0] == '\t' {
				indent += 4
			} else {
				indent++
			}
			s = s[1:]
		}
		if len(s) > 0 && s[0] == '>' {
			quoted = true
			s = s[1:]
			if len(s) > 0 && s[0] == ' ' {
				s = s[1:]
			}
			continue
		}
		return s, indent, quoted
	}
}

func runLen(s string, i int, c byte) int {
	n := 0
	for i+n < len(s) && s[i+n] == c {
		n++
	}
	return n
}

// opensFence reports whether body starts a fenced code block.
func opensFence(body string) (ch byte, n int, ok bool) {
	if len(body) < 3 || (body[0] != '`' && body[0] != '~') {
		return 0, 0, false
	}
	ch = body[0]
	n = runLen(body, 0, ch)
	if n < 3 {
		return 0, 0, false
	}
	if ch == '`' && strings.IndexByte(body[n:], '`') >= 0 {
		return 0, 0, false // that is inline code, not a fence
	}
	return ch, n, true
}

func closesFence(body string, ch byte, n int) bool {
	if len(body) == 0 || body[0] != ch {
		return false
	}
	k := runLen(body, 0, ch)
	return k >= n && strings.TrimSpace(body[k:]) == ""
}

// line runs every line-level rule on one source line.
func (l *linter) line(n int, raw string) {
	body, indent, quoted := stripQuote(raw)
	if l.inFence {
		if closesFence(body, l.fenceChar, l.fenceLen) {
			l.inFence = false
		}
		return
	}
	if ch, k, ok := opensFence(body); ok {
		l.inFence, l.fenceChar, l.fenceLen, l.fenceLine = true, ch, k, n
		l.inTable = false
		l.prevBody = ""
		return
	}
	trim := strings.TrimSpace(body)

	// Lines indented 4 or more that do not continue a table are indented code.
	if !(indent >= 4 && !l.inTable) {
		l.table(n, trim)
	}
	defer func() {
		l.prevBody = trim
		l.prevLine = n
	}()

	if l.structure(n, trim) {
		return
	}
	if indent < 4 {
		l.heading(n, trim)
	}
	if quoted {
		l.alert(n, trim)
	}
	l.inline(n, body)
}

func (l *linter) heading(n int, trim string) {
	k := runLen(trim, 0, '#')
	if k < 1 || k > 6 {
		return
	}
	if k < len(trim) && trim[k] != ' ' && trim[k] != '\t' {
		return
	}
	if k == 1 {
		l.h1Count++
		if l.h1Count == 2 {
			l.add("PL003", Info, n, "second level-1 heading; gnoweb already shows the realm path as the page title")
		}
	}
	if l.lastHeading > 0 && k > l.lastHeading+1 {
		l.add("PL002", Warning, n, "heading jumps from level "+itoa(l.lastHeading)+" to level "+itoa(k))
	}
	l.lastHeading = k
}

func (l *linter) alert(n int, trim string) {
	if !strings.HasPrefix(trim, "[!") {
		return
	}
	end := strings.IndexByte(trim, ']')
	if end < 3 {
		return
	}
	kind := trim[2:end]
	for i := 0; i < len(kind); i++ {
		c := kind[i]
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z') {
			return
		}
	}
	if !contains(alertTypes, strings.ToLower(kind)) {
		l.add("PL016", Warning, n, "alert type "+strconv.Quote(kind)+" is unknown; gnoweb draws it as info (known: "+knownAlerts+")")
	}
}

// ---- tables ----

func (l *linter) endTable() { l.inTable = false }

func (l *linter) table(n int, trim string) {
	if trim == "" {
		l.endTable()
		return
	}
	if l.inTable {
		if got := countCells(trim); got != l.tableCol {
			l.add("PL008", Warning, n, "table row has "+itoa(got)+" cells but the table has "+itoa(l.tableCol)+"; extra cells are dropped and missing ones left empty")
		}
		return
	}
	if l.prevBody != "" && isDelimiterRow(trim) && strings.IndexByte(l.prevBody, '|') >= 0 {
		h, d := countCells(l.prevBody), countCells(trim)
		if h != d {
			l.add("PL008", Error, l.prevLine, "header has "+itoa(h)+" cells but the delimiter row has "+itoa(d)+"; this is not drawn as a table")
			return
		}
		l.inTable = true
		l.tableCol = d
	}
}

func isDelimiterRow(trim string) bool {
	if strings.IndexByte(trim, '|') < 0 || strings.IndexByte(trim, '-') < 0 {
		return false
	}
	for _, cell := range splitCells(trim) {
		c := strings.TrimSpace(cell)
		if c == "" {
			continue
		}
		if c[0] == ':' {
			c = c[1:]
		}
		if len(c) > 0 && c[len(c)-1] == ':' {
			c = c[:len(c)-1]
		}
		if c == "" {
			return false
		}
		for i := 0; i < len(c); i++ {
			if c[i] != '-' {
				return false
			}
		}
	}
	return true
}

// splitCells splits a table row on unescaped pipes outside code spans,
// dropping one leading and one trailing pipe.
func splitCells(row string) []string {
	row = strings.TrimSpace(row)
	var cells []string
	start := 0
	i := 0
	for i < len(row) {
		switch row[i] {
		case '\\':
			i += 2
			continue
		case '`':
			k := runLen(row, i, '`')
			if j := findRun(row, i+k, '`', k); j >= 0 {
				i = j + k
			} else {
				i += k
			}
			continue
		case '|':
			cells = append(cells, row[start:i])
			start = i + 1
		}
		i++
	}
	if start > len(row) {
		start = len(row)
	}
	cells = append(cells, row[start:])
	if len(cells) > 0 && strings.TrimSpace(cells[0]) == "" && strings.HasPrefix(row, "|") {
		cells = cells[1:]
	}
	if len(cells) > 0 && strings.TrimSpace(cells[len(cells)-1]) == "" && len(row) > 0 && row[len(row)-1] == '|' && !strings.HasSuffix(row, "\\|") {
		cells = cells[:len(cells)-1]
	}
	return cells
}

func countCells(row string) int { return len(splitCells(row)) }

// findRun finds the next run of exactly k copies of c at or after i.
func findRun(s string, i int, c byte, k int) int {
	for i < len(s) {
		if s[i] == c {
			r := runLen(s, i, c)
			if r == k {
				return i
			}
			i += r
			continue
		}
		i++
	}
	return -1
}

// ---- gno-* blocks ----

// tagLine reports whether the whole trimmed line is one HTML tag.
func tagLine(trim string) (name string, closing bool, ok bool) {
	if len(trim) < 3 || trim[0] != '<' || trim[len(trim)-1] != '>' || strings.IndexByte(trim[1:], '<') >= 0 {
		return "", false, false
	}
	rest := trim[1 : len(trim)-1]
	if strings.HasPrefix(rest, "/") {
		closing = true
		rest = rest[1:]
	}
	j := 0
	for j < len(rest) && isNameChar(rest[j]) {
		j++
	}
	if j == 0 || !isAlpha(rest[0]) {
		return "", false, false
	}
	return strings.ToLower(rest[:j]), closing, true
}

func isAlpha(c byte) bool { return c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' }

func isNameChar(c byte) bool {
	return isAlpha(c) || c >= '0' && c <= '9' || c == '-'
}

// structure tracks gno-columns and the nesting depth of gno-* blocks. It
// returns true when the line is a lone structural tag.
func (l *linter) structure(n int, trim string) bool {
	if trim == "|||" && len(l.colOpen) > 0 {
		l.add("PL010", Warning, n, "\"|||\" no longer separates columns; write <gno-columns-sep> on its own line")
		return true
	}
	name, closing, ok := tagLine(trim)
	if !ok {
		return false
	}
	switch name {
	case "gno-columns":
		if closing {
			if len(l.colOpen) == 0 {
				l.add("PL010", Error, n, "</gno-columns> has no matching <gno-columns>")
			} else {
				l.colOpen = l.colOpen[:len(l.colOpen)-1]
			}
			l.leave()
			return true
		}
		l.colOpen = append(l.colOpen, n)
		l.enter(n)
		return true
	case "gno-columns-sep":
		if len(l.colOpen) == 0 {
			l.add("PL010", Warning, n, "<gno-columns-sep> outside a <gno-columns> block")
		}
		return true
	case "gno-frame", "gno-details":
		if closing {
			l.leave()
		} else {
			l.enter(n)
		}
		return true
	}
	return false
}

func (l *linter) enter(n int) {
	l.nestDepth++
	if l.nestDepth > maxGnoNesting {
		l.add("PL011", Warning, n, "gno-* blocks nested "+itoa(l.nestDepth)+" deep; gnoweb stops at "+itoa(maxGnoNesting)+" and drops the extra opener")
	}
}

func (l *linter) leave() {
	if l.nestDepth > 0 {
		l.nestDepth--
	}
}

// ---- inline: links, images, raw html ----

func (l *linter) inline(n int, s string) {
	var stack []int
	i := 0
	// Positions (relative to this line) before which a destination, an angle
	// destination or a quoted title is known not to close. They stop repeated
	// failed scans from making the scan quadratic on inputs such as "[x](".
	badFrom := len(s) + 1
	for i < len(s) {
		switch s[i] {
		case '\\':
			i += 2
			continue
		case '`':
			k := runLen(s, i, '`')
			if j := findRun(s, i+k, '`', k); j >= 0 {
				i = j + k
			} else {
				i += k
			}
			continue
		case '[':
			stack = append(stack, i)
		case ']':
			if len(stack) > 0 {
				start := stack[len(stack)-1]
				stack = stack[:len(stack)-1]
				if i+1 < len(s) && s[i+1] == '(' && i+2 < badFrom {
					dest, end, ok, why := parseDest(s, i+2)
					if !ok && why == failToEnd {
						// Nothing after this "](" closes a destination, an angle
						// destination or a quoted title on this line.
						badFrom = i + 2
					}
					if ok {
						isImg := start > 0 && s[start-1] == '!' && !(start > 1 && s[start-2] == '\\')
						l.link(n, s[start+1:i], dest, isImg)
						i = end
						continue
					}
				}
			}
		case '<':
			if end := l.htmlAt(n, s, i); end > i {
				i = end
				continue
			}
		}
		i++
	}
}

func skipBlanks(s string, j int) int {
	for j < len(s) && (s[j] == ' ' || s[j] == '\t') {
		j++
	}
	return j
}

// parseDest reads an inline link destination starting just after "](".
// It returns the destination and the index just after the closing ")".
const (
	failNone  = iota
	failOther // stopped early (for example at a space); a later "](" may succeed
	failToEnd // the scan reached the end of the line without a closing ")"
)

func parseDest(s string, j int) (dest string, end int, ok bool, why int) {
	j = skipBlanks(s, j)
	if j < len(s) && s[j] == '<' {
		k := strings.IndexByte(s[j+1:], '>')
		if k < 0 {
			return "", 0, false, failOther
		}
		dest = s[j+1 : j+1+k]
		j = j + 1 + k + 1
	} else {
		start := j
		depth := 0
	loop:
		for j < len(s) {
			switch s[j] {
			case '\\':
				j += 2
				continue
			case ' ', '\t':
				break loop
			case '(':
				depth++
			case ')':
				if depth == 0 {
					break loop
				}
				depth--
			}
			j++
		}
		if j > len(s) {
			j = len(s)
		}
		dest = s[start:j]
	}
	j = skipBlanks(s, j)
	if j < len(s) && (s[j] == '"' || s[j] == '\'') {
		k := strings.IndexByte(s[j+1:], s[j])
		if k < 0 {
			return "", 0, false, failOther
		}
		j = skipBlanks(s, j+1+k+1)
	}
	if j >= len(s) || s[j] != ')' {
		if j >= len(s) {
			return "", 0, false, failToEnd
		}
		return "", 0, false, failOther
	}
	return dest, j + 1, true, failNone
}

// normScheme lowercases s and drops blanks and control bytes, the way a
// browser reads the start of a URL.
func normScheme(s string) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c <= ' ' || c == 0x7f {
			continue
		}
		if c >= 'A' && c <= 'Z' {
			c += 'a' - 'A'
		}
		b.WriteByte(c)
	}
	return b.String()
}

func excerpt(s string) string {
	if len(s) > 60 {
		s = s[:60] + "..."
	}
	return strconv.Quote(s)
}

func (l *linter) link(n int, text, dest string, isImg bool) {
	norm := normScheme(dest)
	if isImg {
		if strings.TrimSpace(text) == "" {
			l.add("PL006", Warning, n, "image has no alt text")
		}
		if strings.TrimSpace(dest) == "" {
			l.add("PL004", Error, n, "image has an empty source")
			return
		}
		if strings.HasPrefix(norm, "data:") && !strings.HasPrefix(norm, "data:image/svg+xml") {
			l.add("PL006", Error, n, "data: image other than svg is rejected by gnoweb: "+excerpt(dest))
		}
		if strings.HasPrefix(norm, "javascript:") || strings.HasPrefix(norm, "vbscript:") {
			l.add("PL005", Error, n, "image source uses a script scheme: "+excerpt(dest))
		}
		return
	}
	if strings.TrimSpace(text) == "" {
		l.add("PL004", Warning, n, "link has no visible text")
	}
	if strings.TrimSpace(dest) == "" {
		l.add("PL004", Error, n, "link has an empty destination")
		return
	}
	l.checkTarget(n, dest, norm)
}

// checkTarget applies the destination rules shared by links and autolinks.
func (l *linter) checkTarget(n int, dest, norm string) {
	if strings.HasPrefix(norm, "javascript:") || strings.HasPrefix(norm, "vbscript:") || strings.HasPrefix(norm, "data:") {
		l.add("PL005", Error, n, "link uses a script or data scheme: "+excerpt(dest))
		return
	}
	if strings.HasPrefix(norm, "http://") {
		l.add("PL015", Info, n, "link uses plain http: "+excerpt(dest))
	}
	d := strings.TrimSpace(dest)
	if len(d) > 3 && d[0] == '/' && d[2] == '/' && (d[1] == 'r' || d[1] == 'p' || d[1] == 'e') {
		l.checkRealmPath(n, d)
	}
}

// checkRealmPath checks a relative link such as /r/team/app:path.
func (l *linter) checkRealmPath(n int, d string) {
	p := d[3:]
	if k := strings.IndexAny(p, ":?#$"); k >= 0 {
		p = p[:k]
	}
	p = strings.TrimSuffix(p, "/")
	if len(d[:3+len(p)]) > 256 {
		l.add("PL007", Warning, n, "link path is longer than the 256 byte limit for package paths: "+excerpt(d))
		return
	}
	if p == "" {
		l.add("PL007", Warning, n, "link path has no namespace: "+excerpt(d))
		return
	}
	for _, seg := range strings.Split(p, "/") {
		if seg == "" {
			l.add("PL007", Warning, n, "link path has an empty element: "+excerpt(d))
			return
		}
		for i := 0; i < len(seg); i++ {
			c := seg[i]
			ok := c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '_' || c == '-' || c == '.' || c == '~'
			if !ok {
				l.add("PL007", Warning, n, "link path has a character that cannot appear in a package path (lowercase letters, digits, _ and - only): "+excerpt(d))
				return
			}
		}
	}
}

// htmlAt looks at a "<" in running text. It returns the index just past the
// construct it recognised, or i if it is not markup.
func (l *linter) htmlAt(n int, s string, i int) int {
	rest := s[i+1:]
	if rest == "" {
		return i
	}
	if strings.HasPrefix(rest, "!--") {
		k := strings.Index(rest, "-->")
		if k < 0 {
			return len(s)
		}
		return i + 1 + k + 3
	}
	closing := rest[0] == '/'
	st := 0
	if closing {
		st = 1
	}
	j := st
	for j < len(rest) && isNameChar(rest[j]) {
		j++
	}
	if j == st || !isAlpha(rest[st]) {
		return i
	}
	name := strings.ToLower(rest[st:j])
	end := strings.IndexByte(rest, '>')
	if j < len(rest) && (rest[j] == ':' || rest[j] == '@') {
		// autolink such as <https://example.com> or <me@example.com>
		if end > 0 && strings.IndexAny(rest[:end], " \t") < 0 {
			if rest[j] == ':' {
				l.checkTarget(n, rest[:end], normScheme(rest[:end]))
			}
			return i + 1 + end + 1
		}
		return i
	}
	tagText := rest
	next := len(s)
	if end >= 0 {
		tagText = rest[:end]
		next = i + 1 + end + 1
	}
	if !closing {
		l.tag(n, name, tagText)
	}
	return next
}

func (l *linter) tag(n int, name, tagText string) {
	if strings.HasPrefix(name, "gno-") {
		if !contains(gnoTags, name) {
			l.add("PL009", Warning, n, "<"+name+"> is not a tag gnoweb knows")
		} else if name == "gno-columns" || name == "gno-columns-sep" {
			l.add("PL010", Warning, n, "<"+name+"> is only recognised when it is alone on its line")
		}
		return
	}
	if contains(dangerousTags, name) {
		l.add("PL009", Error, n, "<"+name+"> must not appear in a realm page")
		return
	}
	if hasEventHandler(strings.ToLower(tagText)) {
		l.add("PL009", Error, n, "<"+name+"> has an event handler attribute")
		return
	}
	l.add("PL009", Warning, n, "raw HTML <"+name+"> is left out by gnoweb unless its operator turns on unsafe HTML")
}

// hasEventHandler looks for an attribute like onclick= in a lowercased tag.
func hasEventHandler(t string) bool {
	for i := 0; i+3 < len(t); i++ {
		if (t[i] == ' ' || t[i] == '\t' || t[i] == '"' || t[i] == '\'' || t[i] == '/') && t[i+1] == 'o' && t[i+2] == 'n' {
			j := i + 3
			for j < len(t) && t[j] >= 'a' && t[j] <= 'z' {
				j++
			}
			j = skipBlanks(t, j)
			if j > i+3 && j < len(t) && t[j] == '=' {
				return true
			}
		}
	}
	return false
}

// ---- invisible characters ----

func (l *linter) checkInvisible(lines []string) {
	var firstErr, firstWarn, nErr, nWarn int
	var errWhat, warnWhat string
	for li, line := range lines {
		for pos, r := range line {
			what, sev := classifyRune(r, li == 0 && pos == 0)
			switch sev {
			case Error:
				nErr++
				if firstErr == 0 {
					firstErr, errWhat = li+1, what
				}
			case Warning:
				nWarn++
				if firstWarn == 0 {
					firstWarn, warnWhat = li+1, what
				}
			}
		}
	}
	if nErr > 0 {
		l.add("PL012", Error, firstErr, errWhat+" ("+itoa(nErr)+" in total); these can reorder or hide text")
	}
	if nWarn > 0 {
		l.add("PL012", Warning, firstWarn, warnWhat+" ("+itoa(nWarn)+" in total)")
	}
}

func classifyRune(r rune, atStart bool) (string, Severity) {
	switch {
	case r >= 0x202A && r <= 0x202E, r >= 0x2066 && r <= 0x2069:
		return "bidirectional override character U+" + hex4(int(r)), Error
	case r == 0:
		return "NUL byte", Error
	case r == 0xFEFF && atStart:
		return "", Info
	case r >= 0x200B && r <= 0x200F, r == 0x2060, r == 0xFEFF:
		return "zero-width character U+" + hex4(int(r)), Warning
	case r < 0x20 && r != '\t' && r != '\n' && r != '\r', r == 0x7f:
		return "control character U+" + hex4(int(r)), Warning
	}
	return "", Info
}

func hex4(v int) string {
	const digits = "0123456789ABCDEF"
	b := []byte{'0', '0', '0', '0'}
	for i := 3; i >= 0 && v > 0; i-- {
		b[i] = digits[v%16]
		v /= 16
	}
	return string(b)
}
