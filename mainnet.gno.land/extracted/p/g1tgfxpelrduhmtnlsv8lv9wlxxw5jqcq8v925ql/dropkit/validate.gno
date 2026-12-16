package dropkit

import (
	"encoding/base64"
	"strings"
)

const (
	MaxTitleLen = 120
	MaxBioLen   = 280
	MaxNoteLen  = 280
	MaxLinkLen  = 256
	MaxBriefLen = 600
	MinHandle   = 3
	MaxHandle   = 24
)

// IsHex32 reports whether s is a lowercase hex encoding of 32 bytes
// (for example a sha256 digest).
func IsHex32(s string) bool {
	if len(s) != 64 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) {
			return false
		}
	}
	return true
}

// IsHandle reports whether s is a valid desk handle: 3-24 characters of
// lowercase letters, digits, '-' or '_', starting with a letter.
func IsHandle(s string) bool {
	if len(s) < MinHandle || len(s) > MaxHandle {
		return false
	}
	if s[0] < 'a' || s[0] > 'z' {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-' || c == '_') {
			return false
		}
	}
	return true
}

// IsBoxPubKey reports whether s is a standard base64 encoding of a
// 32-byte X25519 public key (the key a source encrypts to).
func IsBoxPubKey(s string) bool {
	if len(s) != 44 {
		return false
	}
	b, err := base64.StdEncoding.DecodeString(s)
	return err == nil && len(b) == 32
}

// IsLink reports whether s is an acceptable pointer to encrypted content:
// ipfs://, ar://, or https:// with no whitespace or markdown-breaking
// characters, at most MaxLinkLen bytes.
func IsLink(s string) bool {
	if len(s) == 0 || len(s) > MaxLinkLen {
		return false
	}
	ok := strings.HasPrefix(s, "ipfs://") || strings.HasPrefix(s, "ar://") || strings.HasPrefix(s, "https://")
	if !ok {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c <= ' ' || c == '(' || c == ')' || c == '[' || c == ']' || c == '<' || c == '>' || c == '"' || c == '`' || c > '~' {
			return false
		}
	}
	return true
}

// CleanText trims s, rejects it when longer than max bytes, and replaces
// characters that would break the Markdown pages (newlines, pipes, angle
// brackets, backticks) with safe ones. It returns ok=false when the trimmed
// text is too long.
func CleanText(s string, max int) (string, bool) {
	s = strings.TrimSpace(s)
	if len(s) > max {
		return "", false
	}
	r := strings.NewReplacer(
		"\r", " ", "\n", " ", "\t", " ",
		"|", "/", "<", "(", ">", ")", "`", "'",
		"[", "(", "]", ")", "#", "", "*", "",
	)
	return r.Replace(s), true
}
