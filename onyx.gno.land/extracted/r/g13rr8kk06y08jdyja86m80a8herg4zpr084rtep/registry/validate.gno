package registry

import "strings"

// Input limits. Kept deliberately small: every byte is stored on-chain.
const (
	maxGuildIDLen     = 32
	minGuildIDLen     = 3
	maxNameLen        = 64
	maxDescriptionLen = 280
	maxRepoLen        = 100
	maxRepoURLLen     = 200
	maxPRNumber       = 1000000000
	maxNoteLen        = 280
	maxReasonLen      = 280
)

// validateGuildID: lowercase slug, 3-32 chars, [a-z0-9-], no leading,
// trailing or doubled hyphen.
func validateGuildID(id string) {
	if len(id) < minGuildIDLen || len(id) > maxGuildIDLen {
		panic("guild id must be 3-32 characters")
	}
	for i := 0; i < len(id); i++ {
		c := id[i]
		isAlnum := (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')
		if isAlnum {
			continue
		}
		if c == '-' && i > 0 && i < len(id)-1 && id[i-1] != '-' {
			continue
		}
		panic("guild id may only contain a-z, 0-9 and single inner hyphens")
	}
}

// validateText enforces a length cap and rejects control characters
// (including newlines), which keeps rendered Markdown single-line.
func validateText(field, s string, minLen, maxLen int) string {
	s = strings.TrimSpace(s)
	if len(s) < minLen {
		panic(field + " is required")
	}
	if len(s) > maxLen {
		panic(field + " is too long")
	}
	for _, r := range s {
		if r < 0x20 || r == 0x7f || r == 0xfffd {
			panic(field + " contains invalid characters")
		}
	}
	return s
}

// validateRepo accepts "owner/name" with GitHub-compatible characters.
func validateRepo(repo string) string {
	repo = strings.TrimSpace(repo)
	if len(repo) == 0 || len(repo) > maxRepoLen {
		panic("repository must be 1-100 characters, formatted owner/name")
	}
	parts := strings.Split(repo, "/")
	if len(parts) != 2 || parts[0] == "" || parts[1] == "" {
		panic("repository must be formatted owner/name")
	}
	for _, p := range parts {
		if p == "." || p == ".." {
			panic("repository contains invalid characters")
		}
		for i := 0; i < len(p); i++ {
			c := p[i]
			ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
				(c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.'
			if !ok {
				panic("repository contains invalid characters")
			}
		}
	}
	return repo
}

// validateRepoURL: optional; when present must be an https URL without
// whitespace or Markdown-breaking characters.
func validateRepoURL(u string) string {
	u = strings.TrimSpace(u)
	if u == "" {
		return ""
	}
	if len(u) > maxRepoURLLen {
		panic("repository URL is too long")
	}
	if !strings.HasPrefix(u, "https://") || len(u) <= len("https://") {
		panic("repository URL must start with https://")
	}
	for i := 0; i < len(u); i++ {
		c := u[i]
		if c <= 0x20 || c >= 0x7f || c == '(' || c == ')' || c == '<' ||
			c == '>' || c == '"' || c == '\'' || c == '`' || c == '\\' ||
			c == '[' || c == ']' || c == '|' {
			panic("repository URL contains invalid characters")
		}
	}
	return u
}

func validatePRNumber(n int) {
	if n <= 0 || n > maxPRNumber {
		panic("pull request number must be a positive integer")
	}
}

// validateCommit accepts a full SHA-1 (40) or SHA-256 (64) hex hash and
// returns it lower-cased. Abbreviated hashes are rejected: they are
// ambiguous evidence.
func validateCommit(h string) string {
	h = strings.ToLower(strings.TrimSpace(h))
	if len(h) != 40 && len(h) != 64 {
		panic("merge commit must be a full 40 or 64 character hex hash")
	}
	for i := 0; i < len(h); i++ {
		c := h[i]
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) {
			panic("merge commit must be hexadecimal")
		}
	}
	return h
}

func validateAddress(field string, a address) {
	if !a.IsValid() {
		panic(field + " is not a valid address")
	}
}
