// PKGPATH: gno.land/r/moul/main
package main

import (
	"testing"

	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/graph/v0"
	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/lineage/v0"
	"gno.land/p/nt/testutils/v0"
	v1 "gno.land/r/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/v1"
)

// FROZEN: nobody writes v1 again, and any number of children build on it with
// no power over it. Two independent children here, each adding its own scope.
var kids [2]*graph.Graph

func main(cur realm) {
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	testing.SetRealm(testing.NewUserRealm(alice))
	v1.Set(cross(cur), bob, "", 80)
	testing.SetRealm(testing.NewUserRealm(bob))
	v1.Set(cross(cur), alice, "", 60)

	testing.SetRealm(testing.NewUserRealm(v1.Owner()))
	v1.Freeze(cross(cur))
	println("v1:", v1.State())

	for i, prefix := range []string{"one:", "two:"} {
		k, err := graph.NewGraph(prefix, v1.Reader(), lineage.Follow)
		if err != nil {
			panic(err.Error())
		}
		if err := k.Set(prefix, alice, bob, 10*(i+1), 1); err != nil {
			panic(err.Error())
		}
		if err := k.Set(prefix, bob, alice, 10*(i+1), 1); err != nil {
			panic(err.Error())
		}
		kids[i] = k
	}
	for i, k := range kids {
		println("child", i, "inherits", k.Mutual("", alice, bob),
			"| own one:", k.Mutual("one:", alice, bob), "| own two:", k.Mutual("two:", alice, bob))
	}
	println("v1 untouched: one:", v1.Reader().Mutual("one:", alice, bob), "two:", v1.Reader().Mutual("two:", alice, bob))
}

// Output:
// v1: frozen
// child 0 inherits 60 | own one: 10 | own two: 0
// child 1 inherits 60 | own one: 0 | own two: 20
// v1 untouched: one: 0 two: 0
