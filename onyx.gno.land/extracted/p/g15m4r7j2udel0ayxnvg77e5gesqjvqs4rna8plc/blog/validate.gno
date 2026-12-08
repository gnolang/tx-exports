package blog

import (
	"strings"
	"unicode/utf8"
)

// Input bounds. Lengths are in runes so a multi-byte title or body is not
// rejected early for its byte size.
const (
	MinSlugLength   = 3
	MaxSlugLength   = 50
	MinTitleLength  = 3
	MaxTitleLength  = 100
	MinBodyLength   = 10
	MaxBodyLength   = 12000
	MaxTagsLength   = 100
	MaxTagCount     = 10
	MaxTagLength    = 20
	MinCommentLength = 1
	MaxCommentLength = 2000
	MaxRepostCommentLength = 500
)

// ValidSlug reports whether slug is 3-50 lowercase ASCII letters, digits or
// hyphens. The charset excludes ':' so a slug can never forge another key.
func ValidSlug(slug string) bool {
	if len(slug) < MinSlugLength || len(slug) > MaxSlugLength {
		return false
	}
	for i := 0; i < len(slug); i++ {
		c := slug[i]
		if (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-' {
			continue
		}
		return false
	}
	return true
}

// ValidTitle reports whether title is 3-100 trimmed runes with no control
// characters. Angle brackets and markdown punctuation are allowed here: the
// render layer escapes them.
func ValidTitle(title string) bool {
	title = strings.TrimSpace(title)
	length := utf8.RuneCountInString(title)
	if length < MinTitleLength || length > MaxTitleLength {
		return false
	}
	for _, r := range title {
		if r < 0x20 || r == 0x7f {
			return false
		}
	}
	return true
}

// ValidBody reports whether body is 10-12000 trimmed runes. The cap is one
// constant on purpose: Onyx charges 100 ugnot per stored byte, so 12,000
// ASCII runes is roughly a 1.2 GNOT deposit (up to 4.8 GNOT for 4-byte runes)
// before realm overhead.
func ValidBody(body string) bool {
	length := utf8.RuneCountInString(strings.TrimSpace(body))
	return length >= MinBodyLength && length <= MaxBodyLength
}

// ValidComment reports whether body is 1-2000 trimmed runes.
func ValidComment(body string) bool {
	length := utf8.RuneCountInString(strings.TrimSpace(body))
	return length >= MinCommentLength && length <= MaxCommentLength
}

// ValidRepostComment reports whether comment is at most 500 runes. An empty
// comment is a plain repost.
func ValidRepostComment(comment string) bool {
	return utf8.RuneCountInString(strings.TrimSpace(comment)) <= MaxRepostCommentLength
}

// ValidMarketID reports whether a post may reference the market. Negative
// ids are rejected; zero means "not tied to a market".
func ValidMarketID(marketID int64) bool {
	return marketID >= 0
}

// ValidTags reports whether tags is a comma-separated list of at most ten
// distinct tokens, each 1-20 characters of [a-z0-9-] after trimming and
// lowercasing, with at most 100 runes in total.
func ValidTags(tags string) bool {
	if utf8.RuneCountInString(strings.TrimSpace(tags)) > MaxTagsLength {
		return false
	}
	seen := make(map[string]bool)
	for _, part := range strings.Split(tags, ",") {
		tag := NormalizeTag(part)
		if tag == "" {
			continue
		}
		if !validTagToken(tag) {
			return false
		}
		if seen[tag] {
			continue
		}
		seen[tag] = true
		if len(seen) > MaxTagCount {
			return false
		}
	}
	return true
}

// ValidTag reports whether one tag token is usable as an index key after
// normalization.
func ValidTag(tag string) bool {
	return validTagToken(NormalizeTag(tag))
}

func validTagToken(tag string) bool {
	if len(tag) == 0 || len(tag) > MaxTagLength {
		return false
	}
	if tag[0] == '-' || tag[len(tag)-1] == '-' {
		return false
	}
	for i := 0; i < len(tag); i++ {
		c := tag[i]
		if (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-' {
			continue
		}
		return false
	}
	return true
}

// NormalizeTag trims and lowercases one tag token.
func NormalizeTag(tag string) string {
	return strings.ToLower(strings.TrimSpace(tag))
}

// NormalizeTags splits, trims, lowercases and de-duplicates a tag list,
// preserving first-seen order.
func NormalizeTags(tags string) []string {
	out := []string{}
	seen := make(map[string]bool)
	for _, part := range strings.Split(tags, ",") {
		tag := NormalizeTag(part)
		if tag == "" || seen[tag] {
			continue
		}
		seen[tag] = true
		out = append(out, tag)
	}
	return out
}

// FormatTags returns the canonical stored form of a tag list.
func FormatTags(tags string) string {
	return strings.Join(NormalizeTags(tags), ", ")
}
