package notice

import (
	"errors"
	"strings"
)

const (
	domain     = "gno.land/"
	maxPathLen = 256
)

// ErrPath is returned for anything that is not a full package path.
var ErrPath = errors.New("not a package path; expected gno.land/r/<namespace>/<name> or gno.land/p/<namespace>/<name>")

// Path is a parsed package path.
type Path struct {
	Kind      string // "r" for a realm, "p" for a pure package
	Namespace string // who may publish there: a g1 address or a registered name
	Name      string // the rest, such as "token/v1"
}

// String returns the full path.
func (p Path) String() string {
	return domain + p.Kind + "/" + p.Namespace + "/" + p.Name
}

// ParsePath parses a full package path. It accepts exactly one spelling of
// each path, so the result can be used as a lookup key.
func ParsePath(s string) (Path, error) {
	if len(s) > maxPathLen || !strings.HasPrefix(s, domain) {
		return Path{}, ErrPath
	}
	parts := strings.Split(s[len(domain):], "/")
	if len(parts) < 3 || (parts[0] != "r" && parts[0] != "p") {
		return Path{}, ErrPath
	}
	for _, part := range parts[1:] {
		if !validSegment(part) {
			return Path{}, ErrPath
		}
	}
	return Path{
		Kind:      parts[0],
		Namespace: parts[1],
		Name:      strings.Join(parts[2:], "/"),
	}, nil
}

// validSegment accepts lower-case letters, digits, '_' and '-', with a letter
// or digit at both ends.
func validSegment(s string) bool {
	if s == "" {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		alnum := (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')
		if alnum {
			continue
		}
		if (c != '_' && c != '-') || i == 0 || i == len(s)-1 {
			return false
		}
	}
	return true
}
