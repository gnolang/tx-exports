package releases

import (
	"errors"
	"strings"
)

// Size caps. A registry is written by anyone who opens a project in it, so
// every caller-supplied string has a ceiling.
const (
	MaxNameLen        = 32
	MaxVersionLen     = 32
	MaxPkgPathLen     = 200
	MaxURLLen         = 300
	MaxNotesLen       = 4096
	MaxReasonLen      = 280
	MaxDescriptionLen = 280
)

// pathDomain is the prefix every release's package path carries. The stage
// page links a release to its realm by stripping it, so "gno.land/r/x/v1"
// becomes the in-site link "/r/x/v1".
const pathDomain = "gno.land"

var (
	ErrInvalidName       = errors.New("releases: invalid project name")
	ErrInvalidVersion    = errors.New("releases: invalid version")
	ErrInvalidPkgPath    = errors.New("releases: invalid package path")
	ErrInvalidText       = errors.New("releases: text too long or not printable")
	ErrInvalidStatus     = errors.New("releases: status cannot be stored")
	ErrInvalidSunset     = errors.New("releases: sunset height must not be negative")
	ErrVersionExists     = errors.New("releases: version already released")
	ErrPathExists        = errors.New("releases: package path already listed")
	ErrNotFound          = errors.New("releases: no such version")
	ErrFinal             = errors.New("releases: a yanked release cannot change status")
	ErrVulnerableIsFinal = errors.New("releases: a vulnerable release can only be yanked")
)

// Release is one version of a project: the package path it was published at,
// what changed, and where it stands.
//
// Project hands Releases out by value, so a caller holding one cannot change
// the registry by writing to it. The quarantined p/demo/releases this package
// revives returned a pointer to a range-loop copy from ByVersion, which looked
// like a handle on the stored release and was not; there is no pointer here
// to get wrong.
type Release struct {
	Version    string // "v1", the key inside its project
	PkgPath    string // "gno.land/r/moul/config/v1", unique inside its project
	URL        string // optional link; the realm itself when empty
	Notes      string // the changelog entry, one item per line
	Status     Status // the stored status; Latest is never stored
	Reason     string // why the status is what it is, shown in banners
	ReleasedAt int64  // block height at which it was listed
	Sunset     int64  // Deprecated only: the height it goes read-only, 0 for never
	Successor  string // optional version to send readers to instead of Latest
}

// Link is where a reader goes to see this release: its URL when one was
// given, the realm's own page otherwise.
func (r Release) Link() string {
	if r.URL != "" {
		return r.URL
	}
	return strings.TrimPrefix(r.PkgPath, pathDomain)
}

// ValidName reports whether s can name a project: a lower-case letter, then
// letters, digits and dashes. It is the realm's render path, so it is kept to
// characters that need no escaping anywhere.
func ValidName(s string) bool {
	if s == "" || len(s) > MaxNameLen || !(s[0] >= 'a' && s[0] <= 'z') {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-') {
			return false
		}
	}
	return true
}

// ValidVersion reports whether s can be a version. Not semver-enforcing, for
// the reason p/moul/forge gives: gno.land versions as v0, v1 with no minor or
// patch, and a registry refusing those would refuse its own ecosystem.
func ValidVersion(s string) bool {
	if s == "" || len(s) > MaxVersionLen || strings.Contains(s, "..") {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
			(c >= '0' && c <= '9') || c == '.' || c == '-' || c == '_' || c == '+'
		if !ok {
			return false
		}
	}
	return true
}

// ValidPkgPath reports whether s looks like a gno.land package path. It does
// not ask the chain whether the package exists: a Draft is listed before its
// code is.
func ValidPkgPath(s string) bool {
	if len(s) > MaxPkgPathLen || !strings.HasPrefix(s, pathDomain+"/") ||
		strings.Contains(s, "..") || strings.Contains(s, "//") || strings.HasSuffix(s, "/") {
		return false
	}
	for i := len(pathDomain) + 1; i < len(s); i++ {
		c := s[i]
		ok := (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') ||
			c == '/' || c == '_' || c == '.' || c == '-'
		if !ok {
			return false
		}
	}
	return true
}

// validText caps a free-text field and refuses control characters other than
// newline and tab. Escaping happens at render time; this only bounds storage.
func validText(s string, max int, multiline bool) bool {
	if len(s) > max {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c == '\n' && multiline {
			continue
		}
		if c < 0x20 && c != '\t' || c == 0x7f {
			return false
		}
	}
	return true
}

func validURL(s string) bool {
	return validText(s, MaxURLLen, false) && !strings.ContainsAny(s, " \t")
}
