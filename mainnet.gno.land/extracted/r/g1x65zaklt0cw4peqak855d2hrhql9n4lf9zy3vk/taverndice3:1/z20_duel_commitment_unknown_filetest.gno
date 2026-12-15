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
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	id := taverndice3.OpenDuel(cross(cur), 1000, taverndice3.CommitOf("alpha-secret"))

	// Only sides 0 (challenger) and 1 (opponent) exist: an unknown
	// side must panic rather than return some commitment.
	_ = taverndice3.DuelCommitment(id, 2)
}

// Error:
// unknown side
