// Package owned: a plain realm using the official p/nt/ownable/v0 (spike s1-session).
// Deployed as a SUB-REALM of sessguard to also test whether allow-paths cover sub-realms.
package owned

import "gno.land/p/nt/ownable/v0"

var o = ownable.NewWithAddress(address("g1tneyp22tla0ruk4e93z5clpa8m6nz63k7wgy6v"))

// Post: the harmless thing a session might be granted for.
func Post(cur realm, s string) string { return "posted:" + s }

// Give: owner-only, via the official ownable check.
func Give(cur realm, to address) string {
	if err := o.TransferOwnership(0, cur, to); err != nil {
		return "error: " + err.Error()
	}
	return "owner is now " + to.String()
}

func Owner() string { return o.Owner().String() }

func Render(path string) string { return "# owned\n\nowner: " + Owner() + "\n" }
