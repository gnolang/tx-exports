// PKGPATH: gno.land/r/moul/main
package main

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	v1 "gno.land/r/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/v1"
	v2 "gno.land/r/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/v2"
	iface "gno.land/r/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/examples/iface/v0"
	reader "gno.land/r/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/examples/reader/v0"
)

// EXTEND: v1 is live and stays live. The owner registers v2; a user writes
// through v2; the edge is in v1, visible to a realm that only imports v1,
// and v2 adds the fields v1 lacks.
func main(cur realm) {
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	carol := testutils.TestAddress("carol")

	println("owner set:", v1.Owner() != "")
	testing.SetRealm(testing.NewUserRealm(v1.Owner()))
	v1.AllowExtension(cross(cur), "gno.land/r/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/v2")

	testing.SetOriginCaller(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	v2.Set(cross(cur), bob, "", 80, "climbing,go")
	testing.SetOriginCaller(bob)
	testing.SetRealm(testing.NewUserRealm(bob))
	v2.Set(cross(cur), alice, "", 70, "go")
	testing.SetOriginCaller(bob)
	testing.SetRealm(testing.NewUserRealm(bob))
	v2.Set(cross(cur), carol, "", 90, "")
	testing.SetOriginCaller(carol)
	testing.SetRealm(testing.NewUserRealm(carol))
	v2.Set(cross(cur), bob, "", 90, "")
	testing.SetOriginCaller(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	v2.SetProfile(cross(cur), "climbing,go", "hello")

	println("v1 mutual(alice,bob):", v1.Reader().Mutual("", alice, bob))
	println("v1 state:", v1.State(), "| v2 rows:", v2.Rows())
	println("v2 tags:", strings.Join(v2.Reader().Tags("", alice, bob), ","))

	// A realm that imports only v1 sees edges written through v2.
	print(reader.Render(alice.String()))

	// A realm that imports only the ABI takes either generation.
	people := []address{alice, bob, carol}
	print(iface.RenderTeams(v1.Reader(), "", people, 2))
	print(iface.RenderTeams(v2.Reader(), "", people, 2))
}

// Output:
// owner set: true
// v1 mutual(alice,bob): 70
// v1 state: live | v2 rows: 3
// v2 tags: climbing,go
// # People `g1v9kxjc…40gh` may like
// | who | score | mutual friends |
// | --- | --- | --- |
// | `g1vdshym…sz94` | 63 | 1 |
//
// ## Their own declarations
// | for | weight | mutual |
// | --- | --- | --- |
// | `g1vfhkyh…vdhu` | 80 | 70 |
//
// | team | members | cohesion |
// | --- | --- | --- |
// | 1 | `g1v9kxjc…40gh` | 0 |
// | 2 | `g1vdshym…sz94`, `g1vfhkyh…vdhu` | 90 |
// | team | members | cohesion |
// | --- | --- | --- |
// | 1 | `g1v9kxjc…40gh` (climbing, go) | 0 |
// | 2 | `g1vdshym…sz94`, `g1vfhkyh…vdhu` | 90 |
