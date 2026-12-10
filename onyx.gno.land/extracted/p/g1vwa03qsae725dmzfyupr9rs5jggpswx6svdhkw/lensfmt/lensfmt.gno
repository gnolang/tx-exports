// Package lensfmt formats public, user-supplied text for read-only views.
package lensfmt

import (
	"strconv"
	"strings"
	"unicode"
)

// EscapeJSON escapes the contents of a JSON string without adding quotes.
func EscapeJSON(input string) string {
	const digits = "0123456789abcdef"
	var text strings.Builder
	for _, char := range input {
		switch {
		case char == '\\' || char == '"':
			text.WriteByte('\\')
			text.WriteRune(char)
		case char < 0x20:
			text.WriteString("\\u00")
			text.WriteByte(digits[char>>4])
			text.WriteByte(digits[char&15])
		default:
			text.WriteRune(char)
		}
	}
	return text.String()
}

// CleanText collapses whitespace and limits the number of Unicode code points.
func CleanText(input string, limit int) string {
	var text strings.Builder
	count := 0
	space := false
	for _, char := range input {
		if unicode.IsSpace(char) || unicode.IsControl(char) {
			space = count > 0
			continue
		}
		if limit > 0 && (count == limit || (space && count+1 == limit)) {
			break
		}
		if space {
			text.WriteByte(' ')
			count++
			space = false
		}
		text.WriteRune(char)
		count++
	}
	return text.String()
}

// EscapeMarkdown makes plain text safe to interpolate into a GFM table cell.
func EscapeMarkdown(input string) string {
	var text strings.Builder
	for _, char := range input {
		switch char {
		case '&':
			text.WriteString("&amp;")
		case '<':
			text.WriteString("&lt;")
		case '>':
			text.WriteString("&gt;")
		case '\\', '|', '`', '*', '_', '[', ']', '(', ')', '~', ':', '.', '@', '!':
			text.WriteByte('\\')
			text.WriteRune(char)
		default:
			text.WriteRune(char)
		}
	}
	return text.String()
}

// FormatStateBadge displays the number of occupied entry slots.
func FormatStateBadge(current, limit int) string {
	if limit <= 0 {
		return "[0/0]"
	}
	return "[" + strconv.Itoa(current) + "/" + strconv.Itoa(limit) + "]"
}
