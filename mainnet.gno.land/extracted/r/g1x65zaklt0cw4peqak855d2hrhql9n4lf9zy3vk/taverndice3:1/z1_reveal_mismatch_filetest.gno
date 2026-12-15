// PKGPATH: gno.land/r/test
package test

import (
	"chain"
	"testing"

	"gno.land/r/g1x65zaklt0cw4peqak855d2hrhql9n4lf9zy3vk/taverndice3"
)

func main(cur realm) {
	challenger := chain.PackageAddress("gno.land/r/test/challenger")
	opponent := chain.PackageAddress("gno.land/r/test/opponent")
	stake := int64(500)

	testing.SetRealm(testing.NewUserRealm(challenger))
	testing.SetOriginSend(chain.Coins{{"ugnot", stake}})
	id := taverndice3.OpenDuel(cross(cur), stake, taverndice3.CommitOf("real-secret"))

	testing.SetRealm(testing.NewUserRealm(opponent))
	testing.SetOriginSend(chain.Coins{{"ugnot", stake}})
	taverndice3.AcceptDuel(cross(cur), id, taverndice3.CommitOf("other-secret"))

	// Wrong secret: the commitment gate must abort the reveal.
	taverndice3.Reveal(cross(cur), id, "wrong-secret")
}

// Error:
// secret does not match commitment
