package ui

import (
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
)

// Text escapes s for inline markdown: on one line, with every character
// that markdown or gnoweb would act on escaped. Use it for any text a user
// typed before putting it in a component that takes markdown.
//
// Beyond the sanitizer, it keeps gnoweb from turning text into a mention or
// a formula: "@alice" and a bare g1 address would become profile links,
// and "$x^2$" math.
func Text(s string) string {
	return quiet(sanitize.InlineText(s))
}

// fullAddress reports whether s starts with what gnoweb's mention parser
// takes for an address: g1 and at least 37 more letters or digits. A
// shortened address (g1abcd…wxyz) is left alone.
func fullAddress(s string) bool {
	if len(s) < 39 || s[0] != 'g' || s[1] != '1' {
		return false
	}
	n := 0
	for i := 2; i < len(s); i++ {
		c := s[i]
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z') {
			break
		}
		n++
	}
	return n >= 37
}

// quiet escapes what sanitize.InlineText leaves for gnoweb to act on in
// gno v1.8.1: '@' (mentions), '$' (math) and a g1 address at the start of
// a word, whose 'g' becomes an entity so the mention parser misses it.
// The sanitizer escapes every backslash, so a backslash in s always starts
// a pair it wrote; the pair is kept as it is, so a sanitizer that escapes
// '$' or '@' itself (gno after v1.8.1) is not escaped twice.
func quiet(s string) string {
	if !strings.ContainsAny(s, "@$g") {
		return s
	}
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch {
		case c == '\\' && i+1 < len(s):
			b.WriteByte(c)
			b.WriteByte(s[i+1])
			i++
		case c == '@' || c == '$':
			b.WriteByte('\\')
			b.WriteByte(c)
		case c == 'g' && (i == 0 || s[i-1] == ' ') && fullAddress(s[i:]):
			b.WriteString("&#103;")
		default:
			b.WriteByte(c)
		}
	}
	return b.String()
}

// Bold returns s, escaped, in bold.
func Bold(s string) string {
	t := Text(s)
	if t == "" {
		return ""
	}
	return "**" + t + "**"
}

// Italic returns s, escaped, in italics.
func Italic(s string) string {
	t := Text(s)
	if t == "" {
		return ""
	}
	return "*" + t + "*"
}

// Code returns s as inline code. Any backticks in s are handled.
func Code(s string) string {
	return sanitize.InlineCode(s)
}

// CodeBlock returns s as a fenced code block with syntax highlighting for
// the given language ("go", "bash", "json", or "" for none).
func CodeBlock(lang, s string) string {
	if lang == "" {
		return sanitize.CodeBlock(s) + "\n"
	}
	return sanitize.LanguageCodeBlock(lang, s) + "\n"
}

// Link returns a markdown link with an escaped label. The href is checked:
// relative paths, https, http and mailto pass; anything else (javascript:,
// data:, protocol-relative //host) is dropped and only the label remains.
func Link(label, href string) string {
	l := Text(label)
	u := sanitize.URL(href)
	if u == "" {
		return l
	}
	if l == "" {
		l = Text(href)
	}
	return "[" + l + "](" + u + ")"
}

// Number formats n with thousands separators: 1234567 → "1,234,567".
func Number(n int64) string {
	neg := n < 0
	var u uint64
	if neg {
		u = uint64(-(n + 1)) + 1 // safe for math.MinInt64
	} else {
		u = uint64(n)
	}
	s := strconv.FormatUint(u, 10)
	var b strings.Builder
	if neg {
		b.WriteByte('-')
	}
	pre := len(s) % 3
	if pre > 0 {
		b.WriteString(s[:pre])
	}
	for i := pre; i < len(s); i += 3 {
		if b.Len() > 0 && !(neg && b.Len() == 1) {
			b.WriteByte(',')
		}
		b.WriteString(s[i : i+3])
	}
	return b.String()
}

// Amount formats an integer amount of a token with the given decimals:
// Amount(1234500000, 6) → "1,234.5". Trailing zeros are dropped.
func Amount(n int64, decimals int) string {
	if decimals <= 0 {
		return Number(n)
	}
	if decimals > 18 {
		decimals = 18
	}
	neg := n < 0
	var u uint64
	if neg {
		u = uint64(-(n + 1)) + 1
	} else {
		u = uint64(n)
	}
	var unit uint64 = 1
	for i := 0; i < decimals; i++ {
		unit *= 10
	}
	whole := u / unit
	frac := u % unit
	s := Number(int64(whole))
	if whole > 1<<62 {
		s = strconv.FormatUint(whole, 10)
	}
	if frac != 0 {
		fs := strconv.FormatUint(frac, 10)
		for len(fs) < decimals {
			fs = "0" + fs
		}
		s += "." + strings.TrimRight(fs, "0")
	}
	if neg {
		s = "-" + s
	}
	return s
}

// Compact formats a number briefly: 950 → "950", 1234 → "1.2k",
// 5600000 → "5.6M", 7.1e9 → "7.1B", 3e12 → "3T".
func Compact(f float64) string {
	neg := f < 0
	if neg {
		f = -f
	}
	units := []string{"", "k", "M", "B", "T"}
	i := 0
	for f >= 999.95 && i < len(units)-1 {
		f /= 1000
		i++
	}
	var s string
	if i == 0 {
		s = Decimal(f, 2)
	} else {
		s = Decimal(f, 1) + units[i]
	}
	if neg && s != "0" {
		s = "-" + s
	}
	return s
}

// Decimal formats f with at most the given number of decimals, dropping
// trailing zeros: Decimal(3.14159, 2) → "3.14", Decimal(2.5, 3) → "2.5".
func Decimal(f float64, decimals int) string {
	if decimals < 0 {
		decimals = 0
	}
	if decimals > 8 {
		decimals = 8
	}
	neg := f < 0
	if neg {
		f = -f
	}
	var scale float64 = 1
	for i := 0; i < decimals; i++ {
		scale *= 10
	}
	if f*scale >= 9e18 {
		// Too large for exact integer rounding; fall back to the float form.
		s := strconv.FormatFloat(f, 'f', decimals, 64)
		if neg {
			s = "-" + s
		}
		return s
	}
	v := uint64(f*scale + 0.5)
	whole := v / uint64(scale)
	frac := v % uint64(scale)
	s := Number(int64(whole))
	if frac != 0 {
		fs := strconv.FormatUint(frac, 10)
		for len(fs) < decimals {
			fs = "0" + fs
		}
		s += "." + strings.TrimRight(fs, "0")
	}
	if neg && v != 0 {
		s = "-" + s
	}
	return s
}

// Percent formats a ratio as a percentage: Percent(0.1234, 1) → "12.3%".
func Percent(ratio float64, decimals int) string {
	return Decimal(ratio*100, decimals) + "%"
}

// Plural returns "1 member" or "3 members": the count, then one or many.
func Plural(n int64, one, many string) string {
	if n == 1 || n == -1 {
		return Number(n) + " " + one
	}
	return Number(n) + " " + many
}

// ShortAddress shortens a bech32 address for display: g1abcd…wxyz.
func ShortAddress(addr string) string {
	if len(addr) <= 13 {
		return addr
	}
	return addr[:6] + "…" + addr[len(addr)-4:]
}

// Ago describes how long ago something happened, from a number of seconds:
// "just now", "45s ago", "12m ago", "3h ago", "5d ago", "8mo ago", "2y ago".
func Ago(seconds int64) string {
	switch {
	case seconds < 5:
		return "just now"
	case seconds < 60:
		return strconv.FormatInt(seconds, 10) + "s ago"
	case seconds < 3600:
		return strconv.FormatInt(seconds/60, 10) + "m ago"
	case seconds < 86400:
		return strconv.FormatInt(seconds/3600, 10) + "h ago"
	case seconds < 30*86400:
		return strconv.FormatInt(seconds/86400, 10) + "d ago"
	case seconds < 365*86400:
		return strconv.FormatInt(seconds/(30*86400), 10) + "mo ago"
	default:
		return strconv.FormatInt(seconds/(365*86400), 10) + "y ago"
	}
}

// oneLine folds line breaks to spaces and trims, for markdown that has to
// stay on one line (a table cell, a list item, a heading).
func oneLine(s string) string {
	if strings.ContainsAny(s, "\r\n") {
		s = strings.ReplaceAll(s, "\r\n", " ")
		s = strings.ReplaceAll(s, "\r", " ")
		s = strings.ReplaceAll(s, "\n", " ")
	}
	return strings.TrimSpace(s)
}

// block makes trusted markdown safe to place inside a container: it trims
// it, ends it with a blank line, and escapes any line that starts with a
// gno-* tag, so the content cannot close or reopen the container around it.
func block(md string) string {
	md = strings.Trim(md, "\n")
	if md == "" {
		return ""
	}
	return md + "\n\n"
}

// containerTags are the gnoweb block tags that open and close on their own
// line. Content placed inside one of them must be balanced, or it could end
// the container early or swallow the rest of the page.
var containerTags = []string{"gno-columns", "gno-frame", "gno-details"}

// inner is block for content placed inside a container (a frame, a column,
// a details block). Nested containers that the content opens and closes
// itself are kept, so a card can hold a grid. A close tag with no matching
// open, or a column separator outside any grid it opened, is escaped so it
// renders as text, and containers the content left open are closed at its
// end.
func inner(md string) string {
	md = block(md)
	if md == "" {
		return ""
	}
	lines := strings.Split(md, "\n")
	depth := make([]int, len(containerTags))
	fence := "" // the open fence's run of backticks or tildes, if any
	for i, l := range lines {
		t := strings.ToLower(strings.TrimLeft(l, " "))
		// Lines inside a fenced code block are text to goldmark, so they
		// neither open nor close anything. A fence closes only on a line of
		// at least as many of the same character and nothing else.
		if fence != "" {
			if run := fenceRun(t); run != "" && run[0] == fence[0] && len(run) >= len(fence) && strings.TrimSpace(t[len(run):]) == "" {
				fence = ""
			}
			continue
		}
		if run := fenceRun(t); run != "" && !(run[0] == '`' && strings.Contains(t[len(run):], "`")) {
			fence = run
			continue
		}
		if !strings.HasPrefix(t, "<gno-") && !strings.HasPrefix(t, "</gno-") {
			continue
		}
		if strings.HasPrefix(t, "<gno-columns-sep") {
			if depth[0] == 0 {
				lines[i] = `\` + l
			}
			continue
		}
		for k, tag := range containerTags {
			if tagLine(t, "<"+tag) {
				depth[k]++
				break
			}
			if tagLine(t, "</"+tag) {
				if depth[k] > 0 {
					depth[k]--
				} else {
					lines[i] = `\` + l
				}
				break
			}
		}
	}
	out := strings.Join(lines, "\n")
	if fence != "" {
		out = strings.TrimRight(out, "\n") + "\n" + fence + "\n\n"
	}
	for k := len(containerTags) - 1; k >= 0; k-- {
		for ; depth[k] > 0; depth[k]-- {
			out += "</" + containerTags[k] + ">\n\n"
		}
	}
	return out
}

// fenceRun returns the run of three or more backticks or tildes that
// starts t, or "" when t does not start a code fence.
func fenceRun(t string) string {
	if len(t) < 3 || (t[0] != '`' && t[0] != '~') {
		return ""
	}
	n := 0
	for n < len(t) && t[n] == t[0] {
		n++
	}
	if n < 3 {
		return ""
	}
	return t[:n]
}

// tagLine reports whether the lowercased line t starts with the tag prefix
// p followed by the end of the tag name.
func tagLine(t, p string) bool {
	if !strings.HasPrefix(t, p) {
		return false
	}
	if len(t) == len(p) {
		return true
	}
	c := t[len(p)]
	return c == '>' || c == ' ' || c == '/' || c == '\t'
}
