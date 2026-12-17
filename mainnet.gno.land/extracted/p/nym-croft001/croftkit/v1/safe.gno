package croftkit

import (
	"errors"
	"net/url"
	"strings"
	"unicode/utf8"

	"gno.land/p/nt/markdown/foreign/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
)

const MaxURLBytes = 512

// SanitizeInline escapes a single-line user string for inline markdown slots
// (titles, headings, link labels). Not idempotent — wrap raw user text once.
func SanitizeInline(s string) string {
	return neutralizeTxLinks(sanitize.InlineText(s))
}

// SanitizeCodeSpan bounds s to maxBytes and safely formats it as an inline
// CommonMark code span using sanitize.InlineCode (prevents backtick breakout).
func SanitizeCodeSpan(s string, maxBytes int) string {
	return sanitize.InlineCode(EnforceBudget(s, maxBytes))
}

// SanitizeBlock sanitizes multi-line untrusted prose (bios, guestbook messages,
// feed posts, community widget output). Escapes <gno-button>, raw HTML blocks,
// reference-link / footnote collisions, bidi/zero-width chars, and $help txlinks.
func SanitizeBlock(s string) string {
	return neutralizeUntrusted(sanitize.Block(s))
}

// EnforceBudget truncates s to at most maxBytes bytes on a valid UTF-8 rune
// boundary, appending "…" (3 bytes) when truncation occurs.
func EnforceBudget(s string, maxBytes int) string {
	if maxBytes <= 0 {
		return ""
	}
	if len(s) <= maxBytes {
		return s
	}
	const ellipsis = "…" // 3 bytes in UTF-8
	if maxBytes <= len(ellipsis) {
		return strings.Repeat(".", maxBytes)
	}
	limit := maxBytes - len(ellipsis)
	// Walk back to a valid UTF-8 rune start so we never split a multi-byte rune.
	cut := limit
	for cut > 0 && !utf8.RuneStart(s[cut]) {
		cut--
	}
	return s[:cut] + ellipsis
}

// SanitizeForTier applies the Blueprint §8.2 output pipeline for a widget slot.
//   - core:      4 KB budget; trusts validated core widget buttons/links.
//   - verified:  2 KB budget; pre-capped before sanitize.BlockRich so fences stay balanced.
//   - community: 1 KB budget; pre-capped before strict block sanitization, boxed in <gno-foreign>.
func SanitizeForTier(out, tier, source string) string {
	budget := BudgetForTier(tier).MaxBytes
	switch tier {
	case TierCore:
		return EnforceBudget(out, budget)
	case TierVerified:
		capLimit := budget
		cleaned := neutralizeUntrusted(sanitize.BlockRich(EnforceBudget(out, capLimit)))
		for len(cleaned) > budget && capLimit > 32 {
			// M-09: halve pre-cap until sanitized output fits without post-sanitization slicing.
			capLimit /= 2
			cleaned = neutralizeUntrusted(sanitize.BlockRich(EnforceBudget(out, capLimit)))
		}
		if len(cleaned) > budget {
			cleaned = "_(widget output exceeded size budget)_"
		}
		return cleaned
	default:
		// Community (or any unrecognized tier) fails closed.
		capLimit := budget
		cleaned := neutralizeUntrusted(sanitize.Block(EnforceBudget(out, capLimit)))
		for len(cleaned) > budget && capLimit > 32 {
			capLimit /= 2
			cleaned = neutralizeUntrusted(sanitize.Block(EnforceBudget(out, capLimit)))
		}
		if len(cleaned) > budget {
			cleaned = "_(widget output exceeded size budget)_"
		}
		label := "Community widget"
		if source != "" {
			label = "Community widget · " + source
		}
		return foreign.ForeignWithLabel(label, cleaned)
	}
}

// ValidateHTTPSURL validates that raw is a well-formed https:// URL with a
// non-empty host (rejecting http://, javascript:, data:, vbscript:, relative URLs,
// markdown destination breakout characters, $help txlinks, and > 512 bytes).
// Returns the lowercase hostname.
func ValidateHTTPSURL(raw string) (string, error) {
	if raw == "" {
		return "", errors.New("url is empty")
	}
	if len(raw) > MaxURLBytes {
		return "", errors.New("url exceeds max length of 512 bytes")
	}
	if err := CheckPrintableSingleLine(raw); err != nil {
		return "", errors.New("url contains invalid characters")
	}
	lower := strings.ToLower(raw)
	if !strings.HasPrefix(lower, "https://") {
		return "", errors.New("url must use https:// scheme")
	}
	if strings.ContainsAny(raw, " \t\n\r()[]\"'<>\\`|") {
		return "", errors.New("url contains disallowed whitespace or delimiters")
	}
	for _, r := range raw {
		if (r >= 0x80 && r <= 0x9f) || r == 0x00a0 || r == 0x1680 ||
			(r >= 0x2000 && r <= 0x200f) || (r >= 0x2028 && r <= 0x202f) ||
			r == 0x205f || (r >= 0x2066 && r <= 0x2069) || r == 0x3000 || r == 0xfeff {
			return "", errors.New("url contains disallowed invisible or unicode whitespace characters")
		}
	}
	if strings.Contains(lower, "$help") || strings.Contains(lower, "%24help") || strings.Contains(lower, "&#36;help") || strings.Contains(lower, "&#x24;help") {
		return "", errors.New("url must not contain gnoweb $help txlink")
	}
	u, err := url.Parse(raw)
	if err != nil {
		return "", errors.New("url is malformed")
	}
	if strings.ToLower(u.Scheme) != "https" {
		return "", errors.New("url must use https:// scheme")
	}
	host := strings.ToLower(u.Hostname())
	if host == "" || !strings.Contains(host, ".") {
		return "", errors.New("url must include a valid domain")
	}
	// Reject userinfo phishing (e.g. https://github.com@evil.com)
	if u.User != nil {
		return "", errors.New("url must not contain userinfo")
	}
	// Also verify against sanitize.URL as defense-in-depth and reject any URL
	// that sanitize.URL had to rewrite or strip (H-07).
	if sanitized := sanitize.URL(raw); sanitized == "" || sanitized != raw {
		return "", errors.New("url rejected by sanitizer")
	}
	return host, nil
}

// CheckPrintableSingleLine rejects ASCII control characters (including newlines),
// DEL (0x7f), and invalid UTF-8.
func CheckPrintableSingleLine(s string) error {
	if !utf8.ValidString(s) {
		return errors.New("invalid UTF-8")
	}
	for _, r := range s {
		if r < 0x20 || r == 0x7f {
			return errors.New("control characters are not allowed")
		}
	}
	return nil
}

// CheckPrintableMultiline allows \n and \t alongside printable UTF-8 runes,
// rejecting all other ASCII control characters (including NUL and bare CR).
func CheckPrintableMultiline(s string) error {
	if !utf8.ValidString(s) {
		return errors.New("invalid UTF-8")
	}
	for _, r := range s {
		if r == '\n' || r == '\t' {
			continue
		}
		if r < 0x20 || r == 0x7f {
			return errors.New("control characters are not allowed")
		}
	}
	return nil
}

// neutralizeUntrusted applies defense-in-depth neutralization for gnoweb
// interactive tags, raw HTML tags, dangerous URL schemes, and $help txlinks.
func neutralizeUntrusted(s string) string {
	s = neutralizeGnoTags(s)
	s = neutralizeTxLinks(s)
	s = neutralizeDangerousSchemes(s)
	return s
}

// hasFoldPrefix checks whether s[offset:] begins with lowercase ASCII prefix
// using O(len(prefix)) zero-allocation byte comparisons.
func hasFoldPrefix(s string, offset int, lowerPrefix string) bool {
	if offset+len(lowerPrefix) > len(s) {
		return false
	}
	for j := 0; j < len(lowerPrefix); j++ {
		c := s[offset+j]
		if c >= 'A' && c <= 'Z' {
			c += 'a' - 'A'
		}
		if c != lowerPrefix[j] {
			return false
		}
	}
	return true
}

// neutralizeTxLinks prevents untrusted markdown from emitting working gnoweb
// $help transaction links (including percent- or entity-encoded forms).
func neutralizeTxLinks(s string) string {
	var b strings.Builder
	changed := false
	i := 0
	for i < len(s) {
		c := s[i]
		if c == '$' && hasFoldPrefix(s, i, "$help") {
			if !changed {
				b.Grow(len(s) + 16)
				b.WriteString(s[:i])
				changed = true
			}
			b.WriteString("blocked-txlink")
			i += 5
			continue
		}
		if c == '%' && hasFoldPrefix(s, i, "%24help") {
			if !changed {
				b.Grow(len(s) + 16)
				b.WriteString(s[:i])
				changed = true
			}
			b.WriteString("blocked-txlink")
			i += 7
			continue
		}
		if c == '&' && hasFoldPrefix(s, i, "&#36;help") {
			if !changed {
				b.Grow(len(s) + 16)
				b.WriteString(s[:i])
				changed = true
			}
			b.WriteString("blocked-txlink")
			i += 9
			continue
		}
		if c == '&' && hasFoldPrefix(s, i, "&#x24;help") {
			if !changed {
				b.Grow(len(s) + 16)
				b.WriteString(s[:i])
				changed = true
			}
			b.WriteString("blocked-txlink")
			i += 10
			continue
		}
		if changed {
			b.WriteByte(c)
		}
		i++
	}
	if !changed {
		return s
	}
	return b.String()
}

var blockedTagPrefixes = []string{
	"<gno-", "</gno-",
	"<script", "</script",
	"<iframe", "</iframe",
	"<object", "</object",
	"<embed", "</embed",
	"<meta", "<base",
	"<input", "<button", "</button",
	"<details", "</details",
	"<video", "</video",
	"<audio", "</audio",
	"<a ", "<a\t", "<a\n", "<a/", "</a>",
	"<form", "</form",
	"<img", "<svg", "<style", "</style",
	"<!--",
}

// neutralizeGnoTags escapes any remaining case-insensitive <gno-* or </gno-*
// tags as well as raw dangerous HTML tags in O(N) time.
func neutralizeGnoTags(s string) string {
	if !strings.Contains(s, "<") {
		return s
	}
	var b strings.Builder
	b.Grow(len(s) + 16)
	i := 0
	for i < len(s) {
		if s[i] == '<' {
			matched := false
			for _, p := range blockedTagPrefixes {
				if hasFoldPrefix(s, i, p) {
					matched = true
					break
				}
			}
			if matched {
				b.WriteString("&lt;")
				i++
				continue
			}
		}
		b.WriteByte(s[i])
		i++
	}
	return b.String()
}

// neutralizeDangerousSchemes breaks javascript:, data:, and vbscript: URIs
// inside markdown links in untrusted content in O(N) time.
func neutralizeDangerousSchemes(s string) string {
	var b strings.Builder
	changed := false
	i := 0
	for i < len(s) {
		c := s[i]
		if (c == 'j' || c == 'J') && hasFoldPrefix(s, i, "javascript:") {
			if !changed {
				b.Grow(len(s) + 16)
				b.WriteString(s[:i])
				changed = true
			}
			b.WriteString("blocked-scheme:")
			i += len("javascript:")
			continue
		}
		if (c == 'v' || c == 'V') && hasFoldPrefix(s, i, "vbscript:") {
			if !changed {
				b.Grow(len(s) + 16)
				b.WriteString(s[:i])
				changed = true
			}
			b.WriteString("blocked-scheme:")
			i += len("vbscript:")
			continue
		}
		if (c == 'd' || c == 'D') && hasFoldPrefix(s, i, "data:") {
			if !changed {
				b.Grow(len(s) + 16)
				b.WriteString(s[:i])
				changed = true
			}
			b.WriteString("blocked-scheme:")
			i += len("data:")
			continue
		}
		if changed {
			b.WriteByte(c)
		}
		i++
	}
	if !changed {
		return s
	}
	return b.String()
}
