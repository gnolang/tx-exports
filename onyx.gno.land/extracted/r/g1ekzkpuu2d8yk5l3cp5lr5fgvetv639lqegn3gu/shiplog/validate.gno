package shiplog

import (
	"strings"
	"unicode/utf8"
)

// Input limits, counted in characters.
const (
	MinNameLen    = 2
	MaxNameLen    = 40
	MaxSummaryLen = 280
	MaxTitleLen   = 80
	MaxURLLen     = 200
	MaxCommentLen = 1000
)

// reservedNamePrefix may not start a project name.
const reservedNamePrefix = "gno"

// cleanLine trims s and checks that it is a non-empty single line of at most
// max characters.
func cleanLine(field, s string, max int) string {
	s = strings.TrimSpace(s)
	if s == "" {
		panic("shiplog: " + field + " must not be empty")
	}
	if !utf8.ValidString(s) {
		panic("shiplog: " + field + " must be valid UTF-8")
	}
	if utf8.RuneCountInString(s) > max {
		panic("shiplog: " + field + " is longer than " + itoa(max) + " characters")
	}
	for _, r := range s {
		if isControl(r) {
			panic("shiplog: " + field + " must be a single line without control characters")
		}
	}
	return s
}

// cleanText is cleanLine for multi-line text: line feeds are allowed, other
// control characters are not.
func cleanText(field, s string, max int) string {
	s = strings.TrimSpace(strings.ReplaceAll(s, "\r\n", "\n"))
	if s == "" {
		panic("shiplog: " + field + " must not be empty")
	}
	if !utf8.ValidString(s) {
		panic("shiplog: " + field + " must be valid UTF-8")
	}
	if utf8.RuneCountInString(s) > max {
		panic("shiplog: " + field + " is longer than " + itoa(max) + " characters")
	}
	for _, r := range s {
		if r != '\n' && isControl(r) {
			panic("shiplog: " + field + " must not contain control characters")
		}
	}
	return s
}

func isControl(r rune) bool {
	return r < 0x20 || r == 0x7f
}

// cleanName validates a project name: 2 to 40 characters from
// [A-Za-z0-9 ._-], starting with a letter or digit, single spaces only, and
// no "Gno" prefix in any letter case.
func cleanName(s string) string {
	s = cleanLine("project name", s, MaxNameLen)
	if len(s) < MinNameLen {
		panic("shiplog: project name is shorter than " + itoa(MinNameLen) + " characters")
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch {
		case isAlnum(c):
		case c == ' ' || c == '.' || c == '_' || c == '-':
			if i == 0 {
				panic("shiplog: project name must start with a letter or digit")
			}
			if c == ' ' && s[i-1] == ' ' {
				panic("shiplog: project name must not contain consecutive spaces")
			}
		default:
			panic("shiplog: project name may only contain letters, digits, spaces, '.', '_' and '-'")
		}
	}
	if strings.HasPrefix(strings.ToLower(s), reservedNamePrefix) {
		panic(`shiplog: project name must not start with "Gno"`)
	}
	return s
}

func isAlnum(c byte) bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')
}

// cleanURL validates an absolute http(s) URL made of printable ASCII, with
// none of the characters that would need escaping in a markdown link.
func cleanURL(field, s string) string {
	s = cleanLine(field, s, MaxURLLen)
	rest := ""
	switch {
	case strings.HasPrefix(s, "https://"):
		rest = s[len("https://"):]
	case strings.HasPrefix(s, "http://"):
		rest = s[len("http://"):]
	default:
		panic("shiplog: " + field + " must start with https:// or http://")
	}
	if rest == "" || rest[0] == '/' || rest[0] == '?' || rest[0] == '#' {
		panic("shiplog: " + field + " is missing a host")
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c <= ' ' || c >= 0x7f || strings.IndexByte("\"'<>\\`()[]{}|^", c) >= 0 {
			panic("shiplog: " + field + " contains a character that is not allowed in a URL")
		}
	}
	return s
}

// cleanTag maps user input to one of the Tag constants. Letter case, spaces,
// '-' and '_' are ignored, so "EdgeCase", "edge-case" and "EDGE_CASE" are
// the same tag.
func cleanTag(s string) string {
	folded := strings.ToUpper(strings.TrimSpace(s))
	folded = strings.NewReplacer("_", "", "-", "", " ", "").Replace(folded)
	switch folded {
	case "EDGECASE":
		return TagEdgeCase
	case "UX":
		return TagUX
	case "COMPOSABILITY":
		return TagComposability
	case "ENDORSE":
		return TagEndorse
	}
	panic("shiplog: unknown tag, use one of " + strings.Join(Tags(), ", "))
}

// Tags returns the accepted review tags.
func Tags() []string {
	return []string{TagEdgeCase, TagUX, TagComposability, TagEndorse}
}
