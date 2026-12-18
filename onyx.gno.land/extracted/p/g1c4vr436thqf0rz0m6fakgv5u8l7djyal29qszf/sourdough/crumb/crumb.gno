// Package crumb holds the small helpers shared by the Sourdough templates:
// text validation, paging and JSON strings.
package crumb

import (
	"errors"
	"strconv"
	"strings"
	"unicode/utf8"
)

// Clean trims s and checks that it is valid, single-line text of 1 to max
// characters. It validates input; it does not make text safe for Markdown.
func Clean(s string, max int) (string, error) {
	// Four bytes is the longest UTF-8 character, so reject oversized input
	// before walking it.
	if len(s) > max*4+64 {
		return "", errors.New("text is too long, the limit is " + strconv.Itoa(max) + " characters")
	}
	if !utf8.ValidString(s) {
		return "", errors.New("text is not valid UTF-8")
	}
	s = strings.TrimSpace(s)
	if s == "" {
		return "", errors.New("text is empty")
	}
	for _, r := range s {
		if r < 0x20 || (r >= 0x7f && r < 0xa0) || r == 0x2028 || r == 0x2029 {
			return "", errors.New("text must be a single line without control characters")
		}
	}
	if utf8.RuneCountInString(s) > max {
		return "", errors.New("text is too long, the limit is " + strconv.Itoa(max) + " characters")
	}
	return s, nil
}

// Short abbreviates an address or hash for display.
func Short(s string) string {
	if len(s) <= 13 {
		return s
	}
	return s[:8] + "..." + s[len(s)-4:]
}

// Pages returns how many pages total items need. It is never less than 1.
func Pages(total, size int) int {
	if total <= 0 || size <= 0 {
		return 1
	}
	return (total-1)/size + 1
}

// PageOf reads the page number from a path such as "page/2". Anything that is
// not a page between 1 and pages returns the nearest valid page.
func PageOf(path, prefix string, pages int) int {
	if !strings.HasPrefix(path, prefix) {
		return 1
	}
	n, err := strconv.Atoi(path[len(prefix):])
	if err != nil || n < 1 {
		return 1
	}
	if n > pages {
		return pages
	}
	return n
}

// JSON returns s as a quoted JSON string.
func JSON(s string) string {
	const hex = "0123456789abcdef"
	var b strings.Builder
	b.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch {
		case c == '"' || c == '\\':
			b.WriteByte('\\')
			b.WriteByte(c)
		case c < 0x20:
			b.WriteString("\\u00")
			b.WriteByte(hex[c>>4])
			b.WriteByte(hex[c&15])
		default:
			b.WriteByte(c)
		}
	}
	b.WriteByte('"')
	return b.String()
}
