package recall

import (
	"strconv"
	"strings"
	"unicode/utf8"
)

// checkText accepts one line of plain text. Control characters, line breaks
// and invisible direction marks are refused, because the text is shown to
// people who decide whether to trust a package.
func checkText(field, s string, min, max int) {
	if !utf8.ValidString(s) {
		panic("recall: " + field + " is not valid UTF-8")
	}
	if n := utf8.RuneCountInString(s); n < min || n > max {
		panic("recall: " + field + " must be " + strconv.Itoa(min) + " to " + strconv.Itoa(max) + " characters")
	}
	if strings.TrimSpace(s) != s {
		panic("recall: " + field + " must not start or end with a space")
	}
	for _, r := range s {
		switch {
		case r < 0x20, r >= 0x7f && r < 0xa0, // control characters
			r >= 0x200b && r <= 0x200f, r >= 0x2028 && r <= 0x202e, // invisible, line breaks, direction
			r >= 0x2060 && r <= 0x206f, r == 0xfeff, r == 0x061c:
			panic("recall: " + field + " contains a character that is not allowed")
		}
	}
}

// checkLink accepts an empty string or a plain https URL.
func checkLink(s string) {
	if s == "" {
		return
	}
	const prefix = "https://"
	if len(s) > 200 || !strings.HasPrefix(s, prefix) || len(s) == len(prefix) {
		panic("recall: link must be an https URL of at most 200 characters")
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		alnum := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')
		if !alnum && !strings.Contains("-._~/?#=&%:+,@", string(rune(c))) {
			panic("recall: link contains a character that is not allowed")
		}
	}
}

// escape makes user text inert in Markdown by escaping all ASCII punctuation.
func escape(s string) string {
	var b strings.Builder
	for _, r := range s {
		if r > 0x20 && r < 0x7f && !(r >= '0' && r <= '9') && !(r >= 'A' && r <= 'Z') && !(r >= 'a' && r <= 'z') {
			b.WriteByte('\\')
		}
		b.WriteRune(r)
	}
	return b.String()
}

// quoteJSON quotes a string that has passed checkText, checkLink or ParsePath.
func quoteJSON(s string) string {
	s = strings.ReplaceAll(s, "\\", "\\\\")
	return "\"" + strings.ReplaceAll(s, "\"", "\\\"") + "\""
}
