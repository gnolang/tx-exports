// PKGPATH: gno.land/r/nym-sealedvote001/council/v1/filetests/council_flow_filetest
package council_flow_filetest

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/nym-sealedvote001/council/v1"
)

func main(cur realm) {
	// Imported realms under gno test load with empty OriginCaller, so council's
	// fail-closed init leaves Owner() empty and blocks owner-only calls.
	testing.SetHeight(100)

	println("owner empty:", council.Owner() == address(""))
	println("domain:", council.Domain())

	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))
	abortVal := revive(func() {
		council.AddMember(cross(cur), alice)
	})
	println("AddMember abort:", abortVal)
	println(council.Render(""))
}

// Output:
// owner empty: true
// domain: gno.land/r/nym-sealedvote001/council/v1
// AddMember abort: council: owner is not initialized
// # Council SealedBallot
//
// - Domain: `gno.land/r/nym-sealedvote001/council/v1`
// - Owner: `(uninitialized)`
// - Current Height: 100
// - Members: 0 ([view](/r/nym-sealedvote001/council/v1:members))
// - Total Polls: 0
//
// ## Polls
//
// No polls created yet.
