package togokit

import (
	"chain/markdown"
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
)

const hexDigits = "0123456789ABCDEF"

// TxLink returns a link that opens fn of the realm at pkgpath in gnoweb, with
// the given parameter names and values filled in.
func TxLink(pkgpath, fn string, kv ...string) string {
	return txlink.Realm(pkgpath).Call(fn, kv...)
}

// PageLink returns a link to a Render page of the realm at pkgpath. Escape
// user-controlled segments of route with EscapePath.
func PageLink(pkgpath, route string) string {
	if i := strings.Index(pkgpath, "/"); i >= 0 {
		pkgpath = pkgpath[i:]
	}
	if route == "" {
		return pkgpath
	}
	return pkgpath + ":" + route
}

// EscapePath encodes s as the last segment of a Render route in a link. Render
// must pass that segment through UnescapePath.
//
// gnoweb decodes a link once but hands a "?" to Render as %3F, so "?" and "%"
// are encoded twice to arrive in a form that has one meaning.
func EscapePath(s string) string {
	var sb strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' ||
			c == '-' || c == '_' || c == '.' || c == '~' {
			sb.WriteByte(c)
			continue
		}
		sb.WriteByte('%')
		if c == '?' || c == '%' {
			sb.WriteString("25")
		}
		sb.WriteByte(hexDigits[c>>4])
		sb.WriteByte(hexDigits[c&15])
	}
	return sb.String()
}

// UnescapePath returns the text that EscapePath put in a link, given the route
// segment Render received.
func UnescapePath(s string) string {
	return strings.ReplaceAll(strings.ReplaceAll(s, "%3F", "?"), "%25", "%")
}

// Escape makes user text safe to place inside a line of markdown or a table
// cell: it neutralizes markup, line breaks and invisible direction marks.
func Escape(s string) string {
	s = markdown.StripBidiAndZeroWidth(s)
	s = markdown.NormalizeBreaks(s)
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.ReplaceAll(s, " ", " ")
	s = strings.ReplaceAll(s, " ", " ")
	s = markdown.EscapeInline(s)
	return strings.ReplaceAll(s, "|", "\\|")
}

// Table renders a markdown table. Pass user text through Escape first.
func Table(headers []string, rows [][]string) string {
	if len(headers) == 0 {
		return ""
	}
	row := func(cells []string) string {
		line := "|"
		for i := range headers {
			cell := ""
			if i < len(cells) {
				cell = strings.ReplaceAll(cells[i], "\n", " ")
			}
			line += " " + cell + " |"
		}
		return line + "\n"
	}
	out := row(headers) + "|" + strings.Repeat(" --- |", len(headers)) + "\n"
	for _, cells := range rows {
		out += row(cells)
	}
	return out
}

// SplitPage splits a Render path such as "polls?page=2" into its route and a
// page number. A missing or malformed page is page 1.
func SplitPage(path string) (route string, page int) {
	route, query := path, ""
	if i := strings.Index(path, "?"); i >= 0 {
		route, query = path[:i], path[i+1:]
	}
	for _, kv := range strings.Split(query, "&") {
		if strings.HasPrefix(kv, "page=") {
			if n, err := strconv.Atoi(kv[len("page="):]); err == nil && n > 0 && n <= 1000000 {
				return route, n
			}
		}
	}
	return route, 1
}

// Pager renders previous and next links for a list of total entries, or ""
// when everything fits on one page.
func Pager(pkgpath, route string, page, size, total int) string {
	if size <= 0 || total <= size {
		return ""
	}
	pages := (total + size - 1) / size
	link := func(label string, n int) string {
		return "[" + label + "](" + PageLink(pkgpath, route+"?page="+strconv.Itoa(n)) + ")"
	}
	var parts []string
	if page > 1 {
		prev := page - 1
		if prev > pages {
			prev = pages
		}
		parts = append(parts, link("← Previous", prev))
	}
	parts = append(parts, "Page "+strconv.Itoa(page)+" of "+strconv.Itoa(pages))
	if page < pages {
		parts = append(parts, link("Next →", page+1))
	}
	return strings.Join(parts, " · ") + "\n"
}

// JSONString quotes s as a JSON string.
func JSONString(s string) string {
	var sb strings.Builder
	sb.WriteByte('"')
	for _, r := range s {
		switch {
		case r == '"' || r == '\\':
			sb.WriteByte('\\')
			sb.WriteRune(r)
		case r == '\n':
			sb.WriteString("\\n")
		case r == '\r':
			sb.WriteString("\\r")
		case r == '\t':
			sb.WriteString("\\t")
		case r < 0x20:
			sb.WriteString("\\u00")
			sb.WriteByte(hexDigits[r>>4])
			sb.WriteByte(hexDigits[r&15])
		default:
			sb.WriteRune(r)
		}
	}
	sb.WriteByte('"')
	return sb.String()
}
