package undercroft

import (
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
)

// cleanLine turns user-supplied text into one bounded line of plain text
// (no control, bidi or zero-width characters). It is stored raw and escaped
// with md() when rendered. When what is non-empty, an empty result panics
// with "<what> is required".
func cleanLine(s string, max int, what string) string {
	s = sanitize.StripBidiAndZeroWidth(s)
	s = strings.TrimSpace(strings.Join(strings.Fields(s), " "))
	s = clip(s, max)
	if s == "" && what != "" {
		panic("undercroft: " + what + " is required")
	}
	return s
}

// md escapes stored plain text for inline markdown.
func md(s string) string { return sanitize.InlineText(s) }

// cleanBlock bounds multi-line visitor text (chambers). It is stored raw and
// neutralised with sanitize.Block inside a <gno-foreign> sandbox on render.
func cleanBlock(s string, max int) string {
	s = sanitize.NormalizeBreaks(sanitize.StripBidiAndZeroWidth(s))
	s = strings.TrimSpace(clip(s, max))
	if s == "" {
		return ""
	}
	return s
}

func firstLine(s string, max int) string {
	if i := strings.IndexByte(s, '\n'); i >= 0 {
		s = s[:i]
	}
	return clip(strings.TrimSpace(s), max)
}

// clip cuts s to at most max runes, adding an ellipsis when it cuts.
func clip(s string, max int) string {
	n := 0
	for i := range s {
		if n == max {
			return s[:i] + "…"
		}
		n++
	}
	return s
}

func validSlug(s string) bool {
	if len(s) == 0 || len(s) > 24 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= 'a' && c <= 'z') && !(c >= '0' && c <= '9') && c != '-' {
			return false
		}
	}
	return true
}

// cleanVerb lowercases and validates a verb typed by a visitor.
func cleanVerb(s string) string {
	s = strings.ToLower(strings.TrimSpace(s))
	if len(s) == 0 || len(s) > 24 {
		panic("undercroft: a verb is 1-24 characters")
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= 'a' && c <= 'z') && !(c >= '0' && c <= '9') && c != '-' && c != ' ' {
			panic("undercroft: verbs use letters, digits, spaces and '-'")
		}
	}
	return s
}

func cleanHandle(s string) string {
	s = strings.TrimSpace(strings.Join(strings.Fields(sanitize.StripBidiAndZeroWidth(s)), " "))
	if len(s) < 2 || len(s) > MaxHandleLen {
		panic("undercroft: a handle is 2-24 characters")
	}
	for _, c := range s {
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') ||
			c == ' ' || c == '-' || c == '\'' || c == '.'
		if !ok {
			panic("undercroft: handles use letters, digits, spaces and - ' .")
		}
	}
	return s
}

// proseOnly renders visitor text as plain paragraphs: every paragraph is
// escaped inline, so no link, image, heading, form or HTML survives.
func proseOnly(s string) string {
	var out []string
	for _, para := range strings.Split(s, "\n\n") {
		if para = strings.TrimSpace(para); para != "" {
			out = append(out, md(para))
		}
	}
	return strings.Join(out, "\n\n")
}
