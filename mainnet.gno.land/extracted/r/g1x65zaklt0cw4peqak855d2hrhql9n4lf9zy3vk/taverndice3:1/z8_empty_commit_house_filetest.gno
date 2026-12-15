// PKGPATH: gno.land/r/test
package test

import (
	"chain"
	"testing"

	"gno.land/r/g1x65zaklt0cw4peqak855d2hrhql9n4lf9zy3vk/taverndice3"
)

func main(cur realm) {
	owner := taverndice3.Owner()
	if len(owner) == 0 {
		owner = chain.PackageAddress("gno.land/r/test/houseowner")
		testing.SetRealm(testing.NewUserRealm(owner))
		taverndice3.InitOwner(cross(cur))
	}

	// The empty secret's commitment must be refused even from the owner.
	testing.SetRealm(testing.NewUserRealm(owner))
	taverndice3.HouseCommit(cross(cur), taverndice3.CommitOf(""))
}

// Error:
// empty-secret commitment not allowed
