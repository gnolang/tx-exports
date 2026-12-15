// PKGPATH: gno.land/r/nym-sealedvote001/govscope/v0/filetests/z_0_filetest
package z_0_filetest

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/nym-sealedvote001/govscope/v0"
)

func main(cur realm) {
	// Imported realms under gno test initialize with an empty OriginCaller,
	// so govscope fails closed (Initialized == false) and rejects mutations.
	testing.SetHeight(100)

	info := govscope.GetDAOInfo()
	println("initialized:", info.Initialized)
	println("domain:", info.Domain)
	println("voting_mode:", govscope.VotingPowerModeOneAddressOneVote)
	println("info_json:", govscope.GetDAOInfoJSON())

	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))
	abortVal := revive(func() {
		govscope.CreateProposal(
			cross(cur),
			"GIP-1",
			"Test Proposal",
			govscope.CategoryGovernance,
			"Summary",
			"Body",
			"",
			100,
			110,
			1,
			govscope.OriginRealmNative,
			"",
			"",
			"",
			"",
		)
	})
	println("CreateProposal abort:", abortVal)
	println(govscope.Render(""))
	println(govscope.Render("delegates"))
}

// Output:
// initialized: false
// domain: gno.land/r/nym-sealedvote001/govscope/v0
// voting_mode: one_address_one_vote
// info_json: {"domain":"gno.land/r/nym-sealedvote001/govscope/v0","initialized":false,"owner":"","name":"","dataMode":"","votingPowerMode":"","defaultQuorumVotes":0,"minVotingBlocks":0,"maxVotingBlocks":0,"allowOpenProposals":false,"proposalCount":0,"delegateCount":0,"verifiedDelegateCount":0,"curatorCount":0,"currentHeight":100}
// CreateProposal abort: govscope: realm is not initialized
// # GovScope
//
// - Domain: `gno.land/r/nym-sealedvote001/govscope/v0`
// - Status: `(uninitialized)`
// - Owner: `(uninitialized)`
// - Data Mode: `(uninitialized)`
// - Voting Model: `one_address_one_vote`
// - Current Height: 100
// - Delegates: 0 registered / 0 verified ([view](/r/nym-sealedvote001/govscope/v0:delegates))
// - Total Proposals: 0
//
// ## Proposals
//
// No proposals created yet.
//
// # Delegate Registry
//
// - Registered Delegates: 0
// - Verified Delegates: 0
// - Voting Model: `one_address_one_vote` (registration does not grant voting power)
// - [Back to GovScope](/r/nym-sealedvote001/govscope/v0)
//
// No registered delegates.
