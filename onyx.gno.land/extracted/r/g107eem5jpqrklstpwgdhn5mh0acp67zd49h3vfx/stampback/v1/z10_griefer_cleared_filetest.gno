// PKGPATH: gno.land/r/test/clear
package clear

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	stampback "gno.land/r/g107eem5jpqrklstpwgdhn5mh0acp67zd49h3vfx/stampback/v1"
)

var (
	alice   = testutils.TestAddress("alice")
	bob     = testutils.TestAddress("bob")
	mallory = testutils.TestAddress("mallory")
)

func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(mallory))
	var ids []uint64
	for i := 0; i < stampback.SenderCap; i++ {
		ids = append(ids, stampback.Post(cross(cur), bob, "buy my token", 720))
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	for _, id := range ids {
		stampback.PickUp(cross(cur), id)
	}
	println(stampback.Waiting(bob))
}

// Output:
// 0

// Gas:
// 23450591

// Storage:
// gno.land/r/g107eem5jpqrklstpwgdhn5mh0acp67zd49h3vfx/stampback/v1: 31
// gno.land/r/test/clear: 0
