// PKGPATH: gno.land/r/moul/main
package main

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	v1 "gno.land/r/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/v1"
)

// Frozen means nobody, the owner included.
func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(v1.Owner()))
	v1.Freeze(cross(cur))
	testing.SetRealm(testing.NewUserRealm(v1.Owner()))
	v1.Set(cross(cur), testutils.TestAddress("bob"), "", 50)
}

// Error:
// lineage: frozen, nobody writes
