// PKGPATH: gno.land/r/nym-tavernwall001/tavernwall/main

package main

import (
	"testing"

	"gno.land/r/nym-tavernwall001/tavernwall"
)

// Tipping without sending any ugnot aborts.
func main(cur realm) {
	alice := address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	bob := address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")
	testing.SetRealm(testing.NewUserRealm(alice))
	tavernwall.PostNote(cross(cur), "tip me")
	testing.SetRealm(testing.NewUserRealm(bob))
	tavernwall.Tip(cross(cur), alice) // no OriginSend set: zero coins
}

// Error:
// tip requires sending ugnot with the call
