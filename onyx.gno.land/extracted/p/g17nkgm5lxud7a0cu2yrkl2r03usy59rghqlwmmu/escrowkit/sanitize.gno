package escrowkit

import (
	"errors"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
)

// CleanText normalizes whitespace, strips control characters and newlines,
// and bounds text to maxLen bytes so state storage remains predictable.
func CleanText(raw string, maxLen int) string {
	var b strings.Builder
	b.Grow(len(raw))
	lastSpace := true
	for i := 0; i < len(raw); i++ {
		c := raw[i]
		if c == '\r' || c == '\n' || c == '\t' {
			if !lastSpace {
				b.WriteByte(' ')
				lastSpace = true
			}
			continue
		}
		if c < 32 || c == 127 {
			continue
		}
		if c == ' ' {
			if !lastSpace {
				b.WriteByte(' ')
				lastSpace = true
			}
			continue
		}
		b.WriteByte(c)
		lastSpace = false
	}
	s := strings.TrimSpace(b.String())
	if maxLen > 0 && len(s) > maxLen {
		s = strings.TrimSpace(s[:maxLen])
	}
	return s
}

// ValidateEvidenceURL validates deliverable/repository URLs.
// Only https:// and ipfs:// schemes are accepted; unsafe schemes (javascript:,
// data:, file:) and markdown/HTML delimiters are strictly rejected.
func ValidateEvidenceURL(raw string, allowEmpty bool) (string, error) {
	s := strings.TrimSpace(raw)
	if s == "" {
		if allowEmpty {
			return "", nil
		}
		return "", errors.New("escrowkit: evidence URL is required")
	}
	if len(s) > 256 {
		return "", errors.New("escrowkit: URL exceeds 256 characters")
	}
	if !strings.HasPrefix(s, "https://") && !strings.HasPrefix(s, "ipfs://") {
		return "", errors.New("escrowkit: URL must start with https:// or ipfs://")
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c <= 32 || c == 127 || c == ')' || c == ']' || c == '(' || c == '[' || c == '<' || c == '>' || c == '"' || c == '\'' || c == '`' {
			return "", errors.New("escrowkit: URL contains disallowed characters")
		}
	}
	return s, nil
}

// SafeInline escapes user text for safe inclusion in Markdown prose.
func SafeInline(s string) string {
	return sanitize.InlineText(s)
}

// SafeCell escapes user text for safe inclusion inside a Markdown table cell.
func SafeCell(s string) string {
	cleaned := CleanText(s, 200)
	escaped := sanitize.InlineText(cleaned)
	return strings.ReplaceAll(escaped, "|", "\\|")
}

// SafeCode wraps text in a backtick fence safe against embedded backticks.
func SafeCode(s string) string {
	return sanitize.InlineCode(s)
}

// EscapeXML escapes special XML characters so dynamic text can never inject
// markup into SVG <text> nodes.
func EscapeXML(s string) string {
	s = strings.ReplaceAll(s, "&", "&amp;")
	s = strings.ReplaceAll(s, "<", "&lt;")
	s = strings.ReplaceAll(s, ">", "&gt;")
	s = strings.ReplaceAll(s, `"`, "&quot;")
	s = strings.ReplaceAll(s, "'", "&#39;")
	return s
}

// ShortAddr shortens a bech32 gno address for compact tables and SVG badges.
func ShortAddr(addr string) string {
	if len(addr) <= 16 {
		return addr
	}
	return addr[:10] + "..." + addr[len(addr)-6:]
}
