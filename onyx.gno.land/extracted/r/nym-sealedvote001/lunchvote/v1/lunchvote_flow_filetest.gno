// PKGPATH: gno.land/r/nym-sealedvote001/lunchvote/v1/filetests/lunchvote_flow_filetest
package lunchvote_flow_filetest

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/nym-sealedvote001/lunchvote/v1"
)

func main(cur realm) {
	// Imported realms under gno test load with empty OriginCaller, so lunchvote's
	// fail-closed init leaves Initialized() == false and blocks mutating calls.
	testing.SetHeight(100)

	println("initialized:", lunchvote.Initialized())
	println("domain:", lunchvote.Domain())

	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))
	abortVal := revive(func() {
		lunchvote.CreatePoll(cross(cur), "Lunch", "Open", []string{"Sushi", "Tacos"}, 100, 105, 110, 1)
	})
	println("CreatePoll abort:", abortVal)
	println(lunchvote.Render(""))
}

// Output:
// initialized: false
// domain: gno.land/r/nym-sealedvote001/lunchvote/v1
// CreatePoll abort: lunchvote: realm is not initialized
// # LunchVote SealedBallot
//
// - Domain: `gno.land/r/nym-sealedvote001/lunchvote/v1`
// - Status: `(uninitialized)`
// - Current Height: 100
// - Total Polls: 0
//
// ## Polls
//
// No polls created yet.
