// PKGPATH: gno.land/r/nym-tavernwall001/tavernwall/main

package main

import (
	"testing"

	"gno.land/r/nym-tavernwall001/tavernwall"
)

// Anti-spam: a second post by the same address in the same block aborts.
func main(cur realm) {
	alice := address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	testing.SetHeight(42)
	testing.SetRealm(testing.NewUserRealm(alice))
	tavernwall.PostNote(cross(cur), "first")
	tavernwall.PostNote(cross(cur), "spam in the same block")
}

// Error:
// one note per block per address; wait for the next block
