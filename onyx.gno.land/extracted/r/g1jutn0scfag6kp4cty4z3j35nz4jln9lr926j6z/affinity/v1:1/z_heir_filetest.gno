// PKGPATH: gno.land/r/moul/main
package main

import (
	"testing"

	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/graph/v0"
	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/lineage/v0"
	"gno.land/p/nt/testutils/v0"
	v1 "gno.land/r/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/v1"
)

// PAUSED + HEIR: this realm is a successor attached to v1 in FOLLOW mode.
// The owner pauses v1 naming it heir; it frees one row and migrates the rest
// into itself, in bounded batches, until v1 is empty. What it reads never
// changes along the way.
var heir *graph.Graph

func main(cur realm) {
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	carol := testutils.TestAddress("carol")

	testing.SetRealm(testing.NewUserRealm(alice))
	v1.Set(cross(cur), bob, "", 80)
	testing.SetRealm(testing.NewUserRealm(bob))
	v1.Set(cross(cur), alice, "", 70)
	testing.SetRealm(testing.NewUserRealm(carol))
	v1.Set(cross(cur), alice, "", 40)

	var err error
	heir, err = graph.NewGraph("", v1.Reader(), lineage.Follow)
	if err != nil {
		panic(err.Error())
	}
	println("before: v1 rows", v1.Rows(), "| heir mutual", heir.Mutual("", alice, bob))

	testing.SetRealm(testing.NewUserRealm(v1.Owner()))
	v1.Pause(cross(cur), "gno.land/r/moul/main")
	println("v1:", v1.State(), "heir", v1.Heir())
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/moul/main"))

	// Free: one row, its deposit back to whoever signs.
	v1.Free(cross(cur), graph.EdgeKey("", carol, alice))
	println("after free: v1 rows", v1.Rows())

	// Migrate: bounded batches, each handed over and deleted in one call.
	batches := 0
	for {
		rows := v1.Migrate(cross(cur), 4)
		if len(rows) == 0 {
			break
		}
		if _, err := heir.Absorb(rows); err != nil {
			panic(err.Error())
		}
		batches++
	}
	println("migrated in", batches, "batches: v1 rows", v1.Rows(), "| heir rows", heir.LocalSize())
	println("after: heir mutual", heir.Mutual("", alice, bob), "| v1 mutual", v1.Reader().Mutual("", alice, bob))
	println("carol's freed edge is gone:", heir.Mutual("", carol, alice) == 0)
}

// Output:
// before: v1 rows 9 | heir mutual 70
// v1: paused heir gno.land/r/moul/main
// after free: v1 rows 8
// migrated in 2 batches: v1 rows 0 | heir rows 8
// after: heir mutual 70 | v1 mutual 0
// carol's freed edge is gone: true
