// PKGPATH: gno.land/r/nym-tavernwall001/tavernwall/main

package main

import (
	"testing"

	"gno.land/r/nym-tavernwall001/tavernwall"
)

// An empty (whitespace-only) note aborts.
func main(cur realm) {
	alice := address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	testing.SetRealm(testing.NewUserRealm(alice))
	tavernwall.PostNote(cross(cur), "   ")
}

// Error:
// note is empty
