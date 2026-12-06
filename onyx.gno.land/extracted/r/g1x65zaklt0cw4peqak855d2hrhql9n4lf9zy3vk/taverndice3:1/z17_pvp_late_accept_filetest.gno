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

	testing.SetRealm(testing.NewUserRealm(challenger))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	id := taverndice3.OpenDuel(cross(cur), 1000, taverndice3.CommitOf("alpha-secret"))

	// The accept window is 90 blocks from the open height: accepting
	// well past it must be refused. (Height can leak in from earlier
	// filetests in a full-suite run, so jump far past any deadline.)
	testing.SetHeight(100000)
	testing.SetRealm(testing.NewUserRealm(opponent))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	taverndice3.AcceptDuel(cross(cur), id, taverndice3.CommitOf("beta-secret"))
}

// Error:
// accept window closed
