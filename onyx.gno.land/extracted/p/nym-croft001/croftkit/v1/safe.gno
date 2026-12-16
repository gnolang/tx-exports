package croftkit

import (
	"errors"
	"net/url"
	"strings"
	"unicode/utf8"

	"gno.land/p/nt/markdown/foreign/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
)

// SanitizeInline escapes a single-line user string for inline markdown slots
// (titles, headings, link labels). Not idempotent — wrap raw user text once.
func SanitizeInline(s string) string {
	return neutralizeTxLinks(sanitize.InlineText(s))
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
		return ellipsis[:maxBytes]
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
//   - verified:  2 KB budget; rich markdown preserved, buttons/txlinks/raw HTML escaped.
//   - community: 1 KB budget; strict block sanitization, boxed in <gno-foreign label="...">.
func SanitizeForTier(out, tier, source string) string {
	budget := BudgetForTier(tier).MaxBytes
	switch tier {
	case TierCore:
		return EnforceBudget(out, budget)
	case TierVerified:
		cleaned := neutralizeUntrusted(sanitize.BlockRich(out))
		return EnforceBudget(cleaned, budget)
	default:
		// Community (or any unrecognized tier) fails closed.
		cleaned := neutralizeUntrusted(sanitize.Block(out))
		cleaned = EnforceBudget(cleaned, budget)
		label := "Community widget"
		if source != "" {
			label = "Community widget · " + source
		}
		return foreign.ForeignWithLabel(label, cleaned)
	}
}

// ValidateHTTPSURL validates that raw is a well-formed https:// URL with a
// non-empty host (rejecting http://, javascript:, data:, vbscript:, relative URLs,
// and whitespace/control characters). Returns the lowercase hostname.
func ValidateHTTPSURL(raw string) (string, error) {
	if raw == "" {
		return "", errors.New("url is empty")
	}
	if err := CheckPrintableSingleLine(raw); err != nil {
		return "", errors.New("url contains invalid characters")
	}
	if strings.ContainsAny(raw, " \t\n\r") {
		return "", errors.New("url must not contain whitespace")
	}
	lower := strings.ToLower(raw)
	if !strings.HasPrefix(lower, "https://") {
		return "", errors.New("url must use https:// scheme")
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
	// Also verify against sanitize.URL as defense-in-depth.
	if sanitize.URL(raw) == "" {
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

// neutralizeTxLinks prevents untrusted markdown from emitting working gnoweb
// $help transaction links (e.g. [Tip](/r/...$help&func=Tip)).
func neutralizeTxLinks(s string) string {
	lower := strings.ToLower(s)
	if !strings.Contains(lower, "$help") {
		return s
	}
	var b strings.Builder
	b.Grow(len(s) + 8)
	i := 0
	for i < len(s) {
		if i+5 <= len(s) && strings.ToLower(s[i:i+5]) == "$help" {
			b.WriteString("&#36;help")
			i += 5
			continue
		}
		b.WriteByte(s[i])
		i++
	}
	return b.String()
}

// neutralizeGnoTags escapes any remaining case-insensitive <gno-* or </gno-*
// tags (e.g. <GNO-BUTTON, <gno-form, <gno-frame, <gno-foreign, <gno-columns)
// as well as raw <script/<iframe/<a HTML tags.
func neutralizeGnoTags(s string) string {
	if !strings.Contains(s, "<") {
		return s
	}
	var b strings.Builder
	b.Grow(len(s) + 16)
	i := 0
	for i < len(s) {
		if s[i] == '<' {
			rest := strings.ToLower(s[i:])
			if hasAnyPrefix(rest,
				"<gno-", "</gno-",
				"<script", "</script",
				"<iframe", "</iframe",
				"<a ", "<a\t", "<a\n", "</a>",
				"<form", "</form",
				"<img", "<svg", "<style",
			) {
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
// inside markdown links in untrusted content.
func neutralizeDangerousSchemes(s string) string {
	lower := strings.ToLower(s)
	if !strings.Contains(lower, "javascript:") &&
		!strings.Contains(lower, "data:") &&
		!strings.Contains(lower, "vbscript:") {
		return s
	}
	var b strings.Builder
	b.Grow(len(s) + 8)
	i := 0
	for i < len(s) {
		rest := strings.ToLower(s[i:])
		switch {
		case strings.HasPrefix(rest, "javascript:"):
			b.WriteString("blocked-scheme:")
			i += len("javascript:")
		case strings.HasPrefix(rest, "vbscript:"):
			b.WriteString("blocked-scheme:")
			i += len("vbscript:")
		case strings.HasPrefix(rest, "data:"):
			b.WriteString("blocked-scheme:")
			i += len("data:")
		default:
			b.WriteByte(s[i])
			i++
		}
	}
	return b.String()
}

func hasAnyPrefix(s string, prefixes ...string) bool {
	for _, p := range prefixes {
		if strings.HasPrefix(s, p) {
			return true
		}
	}
	return false
}
