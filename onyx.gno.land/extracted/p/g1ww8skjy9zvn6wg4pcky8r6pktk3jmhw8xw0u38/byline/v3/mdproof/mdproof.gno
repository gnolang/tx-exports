// Package mdproof provides pure-Gno cryptographic content provenance,
// revision hash-chaining, citation graph parsing, reading-time estimation,
// and strict URL/handle/slug sanitization for on-chain Markdown publishing.
package mdproof

import (
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
)

const (
	MaxCitationsPerArticle = 4
	MinHandleLen           = 3
	MaxHandleLen           = 24
	MaxSlugLen             = 64
)

// HashArticle computes a domain-separated SHA-256 hex digest over an article's
// canonical fields. Length-prefixing prevents field-boundary collision attacks.
func HashArticle(author, title, summary, body string) string {
	var b strings.Builder
	b.WriteString("byline:v3:article\n")
	writeField(&b, "author", author)
	writeField(&b, "title", title)
	writeField(&b, "summary", summary)
	writeField(&b, "body", body)
	sum := sha256.Sum256([]byte(b.String()))
	return hex.EncodeToString(sum[:])
}

// HashRevisionChain links revision v to revision v-1 via SHA-256, creating a
// tamper-evident editorial history verifiable on-chain or off-chain.
func HashRevisionChain(prevChainHash, contentHash string, version int) string {
	payload := "byline:v3:rev:" + strconv.Itoa(version) + ":" + prevChainHash + ":" + contentHash
	sum := sha256.Sum256([]byte(payload))
	return hex.EncodeToString(sum[:])
}

func writeField(b *strings.Builder, name, val string) {
	b.WriteString(name)
	b.WriteByte(':')
	b.WriteString(strconv.Itoa(len(val)))
	b.WriteByte(':')
	b.WriteString(val)
	b.WriteByte('\n')
}

// ParseCitations extracts deduplicated cited post IDs from Markdown body syntax
// (`[[cite:12]]` or `byline://post/12`) up to MaxCitationsPerArticle.
func ParseCitations(body string) []uint64 {
	var ids []uint64
	seen := make(map[uint64]bool)

	addID := func(raw string) {
		if len(ids) >= MaxCitationsPerArticle {
			return
		}
		id, err := strconv.ParseUint(raw, 10, 64)
		if err != nil || id == 0 || seen[id] {
			return
		}
		seen[id] = true
		ids = append(ids, id)
	}

	// Scan [[cite:N]]
	rest := body
	for len(ids) < MaxCitationsPerArticle {
		idx := strings.Index(rest, "[[cite:")
		if idx < 0 {
			break
		}
		after := rest[idx+7:]
		end := strings.Index(after, "]]")
		if end < 0 {
			break
		}
		addID(strings.TrimSpace(after[:end]))
		rest = after[end+2:]
	}

	// Scan byline://post/N
	rest = body
	for len(ids) < MaxCitationsPerArticle {
		idx := strings.Index(rest, "byline://post/")
		if idx < 0 {
			break
		}
		after := rest[idx+14:]
		j := 0
		for j < len(after) && after[j] >= '0' && after[j] <= '9' {
			j++
		}
		if j > 0 {
			addID(after[:j])
		}
		rest = after[j:]
	}

	return ids
}

// MergeCitations combines explicit CSV citation IDs with auto-detected body citations,
// preserving order, deduplicating, excluding selfPostID, and capping at MaxCitationsPerArticle.
func MergeCitations(csvIDs string, body string, selfPostID uint64) []uint64 {
	var out []uint64
	seen := make(map[uint64]bool)

	appendValid := func(id uint64) {
		if id == 0 || id == selfPostID || seen[id] || len(out) >= MaxCitationsPerArticle {
			return
		}
		seen[id] = true
		out = append(out, id)
	}

	if strings.TrimSpace(csvIDs) != "" {
		for _, part := range strings.Split(csvIDs, ",") {
			p := strings.TrimSpace(part)
			if p == "" {
				continue
			}
			if id, err := strconv.ParseUint(p, 10, 64); err == nil {
				appendValid(id)
			}
		}
	}

	for _, id := range ParseCitations(body) {
		appendValid(id)
	}
	return out
}

// SanitizeURL validates and cleans an external or gno.land URL.
// Rejects javascript:, data:, vbscript:, whitespace/control characters, and CRLF.
func SanitizeURL(raw string) (string, bool) {
	u := strings.TrimSpace(raw)
	if u == "" || len(u) > 200 {
		return "", false
	}
	for i := 0; i < len(u); i++ {
		c := u[i]
		if c <= 0x20 || c == 0x7f || c == '<' || c == '>' || c == '"' || c == '\'' {
			return "", false
		}
	}
	lower := strings.ToLower(u)
	if strings.HasPrefix(lower, "https://") ||
		strings.HasPrefix(lower, "http://") ||
		strings.HasPrefix(lower, "gno.land/") {
		return u, true
	}
	return "", false
}

// ValidateHandle checks a creator handle: 3-24 chars, lowercase alphanumeric or underscore,
// starting with a lowercase letter.
func ValidateHandle(raw string) (string, bool) {
	h := strings.ToLower(strings.TrimSpace(raw))
	if len(h) < MinHandleLen || len(h) > MaxHandleLen {
		return "", false
	}
	if h[0] < 'a' || h[0] > 'z' {
		return "", false
	}
	for i := 0; i < len(h); i++ {
		c := h[i]
		isLower := c >= 'a' && c <= 'z'
		isDigit := c >= '0' && c <= '9'
		if !isLower && !isDigit && c != '_' {
			return "", false
		}
	}
	return h, true
}

// ValidateSlug checks a URL slug: 1-64 chars, lowercase alphanumeric or hyphen,
// no leading/trailing hyphen or consecutive hyphens.
func ValidateSlug(raw string) (string, bool) {
	s := strings.ToLower(strings.TrimSpace(raw))
	if len(s) == 0 || len(s) > MaxSlugLen {
		return "", false
	}
	if s[0] == '-' || s[len(s)-1] == '-' {
		return "", false
	}
	prevHyphen := false
	for i := 0; i < len(s); i++ {
		c := s[i]
		isLower := c >= 'a' && c <= 'z'
		isDigit := c >= '0' && c <= '9'
		if c == '-' {
			if prevHyphen {
				return "", false
			}
			prevHyphen = true
			continue
		}
		if !isLower && !isDigit {
			return "", false
		}
		prevHyphen = false
	}
	return s, true
}

// WordCount returns the whitespace-delimited word count of a Markdown body.
func WordCount(body string) int {
	return len(strings.Fields(body))
}

// ReadingMinutes estimates reading duration at 200 words per minute (minimum 1 min).
func ReadingMinutes(body string) int {
	w := WordCount(body)
	if w <= 200 {
		return 1
	}
	return (w + 199) / 200
}
