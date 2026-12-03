// Package handle parses, normalizes and validates external account handles
// written as "name@provider" (for example "alice@github").
//
// It has no state and no dependencies, so any realm can import it to accept
// handles from users in one canonical form. Normalization is deterministic and
// idempotent: the same account always yields the same string.
package handle

import (
	"errors"
	"strings"
)

// Supported providers.
const (
	GitHub  = "github"
	X       = "x"
	Discord = "discord"
)

var (
	ErrFormat          = errors.New("handle: want name@provider")
	ErrUnknownProvider = errors.New("handle: unknown provider")
	ErrInvalidName     = errors.New("handle: invalid name for provider")
)

// Providers returns the supported providers in a fixed order.
func Providers() []string {
	return []string{GitHub, X, Discord}
}

// IsProvider reports whether p is a supported provider (already lowercase).
func IsProvider(p string) bool {
	switch p {
	case GitHub, X, Discord:
		return true
	}
	return false
}

// Handle is a normalized external account handle.
type Handle struct {
	Name     string
	Provider string
}

// String returns the canonical "name@provider" form.
func (h Handle) String() string {
	return h.Name + "@" + h.Provider
}

// Key returns a storage key that sorts handles by provider, then name.
func (h Handle) Key() string {
	return h.Provider + "/" + h.Name
}

// Parse reads "name@provider", trims spaces and a leading "@", lowercases
// both parts and validates the name against the provider's rules.
func Parse(s string) (Handle, error) {
	s = strings.TrimSpace(s)
	s = strings.TrimPrefix(s, "@")
	i := strings.LastIndex(s, "@")
	if i <= 0 || i == len(s)-1 {
		return Handle{}, ErrFormat
	}
	return New(s[:i], s[i+1:])
}

// MustParse is Parse that panics on error.
func MustParse(s string) Handle {
	h, err := Parse(s)
	if err != nil {
		panic(err.Error())
	}
	return h
}

// New normalizes and validates name for provider.
func New(name, provider string) (Handle, error) {
	provider = strings.ToLower(strings.TrimSpace(provider))
	if !IsProvider(provider) {
		return Handle{}, ErrUnknownProvider
	}
	name, err := Normalize(provider, name)
	if err != nil {
		return Handle{}, err
	}
	return Handle{Name: name, Provider: provider}, nil
}

// Normalize returns the canonical form of name for provider, or an error if
// the provider would never accept it.
func Normalize(provider, name string) (string, error) {
	name = strings.ToLower(strings.TrimPrefix(strings.TrimSpace(name), "@"))
	ok := false
	switch provider {
	case GitHub:
		ok = validGitHub(name)
	case X:
		ok = validX(name)
	case Discord:
		ok = validDiscord(name)
	default:
		return "", ErrUnknownProvider
	}
	if !ok {
		return "", ErrInvalidName
	}
	return name, nil
}

// GitHub: 1-39 chars, a-z 0-9 and single hyphens, no hyphen at either end.
func validGitHub(s string) bool {
	if len(s) < 1 || len(s) > 39 {
		return false
	}
	if s[0] == '-' || s[len(s)-1] == '-' {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c == '-' {
			if s[i-1] == '-' {
				return false
			}
			continue
		}
		if !isLower(c) && !isDigit(c) {
			return false
		}
	}
	return true
}

// X: 1-15 chars, a-z 0-9 and underscore.
func validX(s string) bool {
	if len(s) < 1 || len(s) > 15 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !isLower(c) && !isDigit(c) && c != '_' {
			return false
		}
	}
	return true
}

// Discord: 2-32 chars, a-z 0-9 underscore and period, no two periods in a row.
func validDiscord(s string) bool {
	if len(s) < 2 || len(s) > 32 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c == '.' {
			if i > 0 && s[i-1] == '.' {
				return false
			}
			continue
		}
		if !isLower(c) && !isDigit(c) && c != '_' {
			return false
		}
	}
	return true
}

func isLower(c byte) bool { return c >= 'a' && c <= 'z' }
func isDigit(c byte) bool { return c >= '0' && c <= '9' }
