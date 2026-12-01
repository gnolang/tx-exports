// Package access implements project-scoped roles and expiring delegations.
package access

import "gno.land/p/g1asfwry7jqdv5ae5xdm0aduxmn8e6vg7nhdz4qz/realm/validation/v1"

const (
	Maintainer = "maintainer"
	Reviewer   = "reviewer"
)

type Grant struct {
	Role    string
	Expires int64
}

func ValidRole(role string) bool {
	return role == Maintainer || role == Reviewer
}

func (g Grant) Allows(role string, at int64) bool {
	return ValidRole(g.Role) &&
		(g.Role == role || (g.Role == Maintainer && role == Reviewer)) &&
		(g.Expires == 0 || at < g.Expires)
}

// ID accepts stable, URL-safe identifiers and keeps stored keys bounded.
func ID(s string) bool {
	return validation.ID(s)
}

func Digest(s string) bool {
	return validation.Digest(s)
}

// Text permits ordinary printable ASCII in fields shown onchain.
func Text(s string, max int) bool {
	return validation.Text(s, max)
}
