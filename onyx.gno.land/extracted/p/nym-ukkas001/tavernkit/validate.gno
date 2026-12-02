package tavernkit

import "errors"

// MaxPostLen is the maximum post length in runes (characters).
const MaxPostLen = 280

// MinTipUGNot is the minimum tip in ugnot (micro-GNOT). 1 GNOT = 1,000,000 ugnot.
const MinTipUGNot = 1000000

// ValidatePost checks a post text: 1..280 runes, no control characters
// (no newlines, tabs, or other control runes — board posts are single-line).
func ValidatePost(text string) error {
	n := 0
	for _, r := range text {
		if r < 0x20 || r == 0x7F {
			return errors.New("post contains control characters")
		}
		n++
	}
	if n == 0 {
		return errors.New("post is empty")
	}
	if n > MaxPostLen {
		return errors.New("post exceeds 280 characters")
	}
	return nil
}

// Truncate cuts text to at most max runes. If the text is cut, the result
// ends with "..." and is exactly max runes long. max <= 3 truncates hard
// with no ellipsis.
func Truncate(text string, max int) string {
	if max <= 0 {
		return ""
	}
	total := 0
	for _, _ = range text {
		total++
	}
	if total <= max {
		return text
	}
	limit := max
	if max > 3 {
		limit = max - 3
	}
	out := ""
	n := 0
	for _, r := range text {
		if n >= limit {
			break
		}
		out += string(r)
		n++
	}
	if max > 3 {
		return out + "..."
	}
	return out
}

// MinTip returns the minimum tip in ugnot.
func MinTip() int64 {
	return MinTipUGNot
}

// EscapeMD escapes Markdown-special characters so user-supplied text cannot
// inject links, images, or page chrome into Render() output.
func EscapeMD(text string) string {
	out := ""
	for _, r := range text {
		switch r {
		case '\\', '`', '*', '_', '[', ']', '(', ')', '#', '<', '>', '|':
			out += "\\" + string(r)
		default:
			out += string(r)
		}
	}
	return out
}
