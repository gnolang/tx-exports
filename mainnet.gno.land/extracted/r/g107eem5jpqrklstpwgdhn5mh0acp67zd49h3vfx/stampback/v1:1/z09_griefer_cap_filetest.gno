// PKGPATH: gno.land/r/test/griefer
package griefer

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
	for i := 0; i < stampback.SenderCap; i++ {
		stampback.Post(cross(cur), bob, "buy my token", 720)
	}
	stampback.Post(cross(cur), bob, "buy my token", 720)
}

// Error:
// stampback: you already have 8 postcards waiting in this inbox
