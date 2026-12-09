// PKGPATH: gno.land/r/moul/main
package main

import (
	"testing"

	v1 "gno.land/r/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/v1"
)

// A realm that is not the named heir cannot free anything. The path is read
// off the crossing frame, so there is nothing to lie about.
func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(v1.Owner()))
	v1.Pause(cross(cur), "gno.land/r/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/v2")
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/moul/main"))
	v1.Free(cross(cur), "o//x/y")
}

// Error:
// lineage: gno.land/r/moul/main is not the heir
