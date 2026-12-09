// PKGPATH: gno.land/r/moul/main
package main

import (
	"testing"

	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/graph/v0"
	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/lineage/v0"
	"gno.land/p/nt/testutils/v0"
	v1 "gno.land/r/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/v1"
)

// FOLLOW vs SNAPSHOT, from another realm: this one attaches a graph to v1 in
// FOLLOW mode, and pins v1 through Snapshot, BEFORE anything is written. A v1
// write made afterwards shows up in the first and not in the second. The
// examples/scoped and examples/snapshot realms do the same at their deploy,
// and their own tests pin it.
var follow *graph.Graph

func main(cur realm) {
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	var err error
	follow, err = graph.NewGraph("mine:", v1.Reader(), lineage.Follow)
	if err != nil {
		panic(err.Error())
	}
	pin := v1.Snapshot(cross(cur))
	pinned, err := graph.NewGraph("mine:", v1.SnapshotReader(pin), lineage.Pinned)
	if err != nil {
		panic(err.Error())
	}

	testing.SetRealm(testing.NewUserRealm(alice))
	v1.Set(cross(cur), bob, "", 80)
	testing.SetRealm(testing.NewUserRealm(bob))
	v1.Set(cross(cur), alice, "", 60)

	println("v1:", v1.Reader().Mutual("", alice, bob))
	println("follow:", follow.Mutual("", alice, bob))
	println("snapshot #", pin, ":", v1.SnapshotReader(pin).Mutual("", alice, bob))
	println("child of the snapshot:", pinned.Mutual("", alice, bob))
}

// Output:
// v1: 60
// follow: 60
// snapshot # 1 : 0
// child of the snapshot: 0
