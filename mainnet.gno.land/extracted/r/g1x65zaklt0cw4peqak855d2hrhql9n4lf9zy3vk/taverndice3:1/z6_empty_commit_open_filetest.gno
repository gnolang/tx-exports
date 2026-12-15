// PKGPATH: gno.land/r/test
package test

import (
	"chain"
	"testing"

	"gno.land/r/g1x65zaklt0cw4peqak855d2hrhql9n4lf9zy3vk/taverndice3"
)

func main(cur realm) {
	challenger := chain.PackageAddress("gno.land/r/test/challenger")
	testing.SetRealm(testing.NewUserRealm(challenger))
	// The commitment of the empty secret must be refused at the door.
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	taverndice3.OpenDuel(cross(cur), 1000, taverndice3.CommitOf(""))
}

// Error:
// empty-secret commitment not allowed
