// PKGPATH: gno.land/r/test
package test

import (
	"chain"
	"testing"

	"gno.land/r/g1x65zaklt0cw4peqak855d2hrhql9n4lf9zy3vk/taverndice3"
)

func main(cur realm) {
	challenger := chain.PackageAddress("gno.land/r/test/challenger")
	other := chain.PackageAddress("gno.land/r/test/other")
	stake := int64(300)

	testing.SetRealm(testing.NewUserRealm(challenger))
	testing.SetOriginSend(chain.Coins{{"ugnot", stake}})
	id := taverndice3.OpenDuel(cross(cur), stake, taverndice3.CommitOf("alpha-secret"))

	// A third party cannot cancel someone else's open duel.
	testing.SetRealm(testing.NewUserRealm(other))
	taverndice3.CancelOpenDuel(cross(cur), id)
}

// Error:
// only the challenger can cancel an open duel
