// PKGPATH: gno.land/r/moul/main
package main

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	v1 "gno.land/r/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/v1"
)

// The heir's powers are free and migrate. Setting a value is not one of them.
func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(v1.Owner()))
	v1.Pause(cross(cur), "gno.land/r/moul/main")
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/moul/main"))
	v1.Set(cross(cur), testutils.TestAddress("bob"), "", 50)
}

// Error:
// lineage: paused, writes are refused (heir: gno.land/r/moul/main)
