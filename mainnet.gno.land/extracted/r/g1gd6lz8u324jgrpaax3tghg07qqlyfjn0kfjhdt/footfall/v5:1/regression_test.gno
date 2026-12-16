package footfall

import (
	"strconv"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// Regression tests for the issues a review found in v5 before mainnet.

// A revoked snapshot is never proven against, even when its corrected
// replacement ends at the same block and has no root yet.
func TestRevokedSnapshotIsNotProven(cur realm, t *testing.T) {
	app := path("regrevoked")
	testing.SetRealm(testing.NewUserRealm(Admin))
	root, pa, pb := rootedSnapshot(cur, app)
	AttachRoot(cross(cur), net, app, 10, root)
	uassert.True(t, ProveCounted(net, app, 10, alice.String(), pa))
	Revoke(cross(cur), net, app, 10)
	uassert.False(t, ProveCounted(net, app, 10, alice.String(), pa))
	attest(cur, app, 1, 10, 4, 3) // the corrected snapshot, same end height
	uassert.Equal(t, "", SnapshotRoot(net, app, 10))
	uassert.False(t, ProveCounted(net, app, 10, alice.String(), pa))
	SetTeam(cross(cur), net, app, bob.String())
	uassert.AbortsContains(t, cur, "no wallets root to prove against", func() {
		ChallengeTeamWallet(cross(cur), net, app, 10, bob.String(), pb)
	})
}

// A co-signer can attach the root, and cannot attach a different one.
func TestCoSignerAndRoot(cur realm, t *testing.T) {
	app := path("regcosign")
	carol := testutils.TestAddress("carol")
	testing.SetRealm(testing.NewUserRealm(Admin))
	SetAttestor(cross(cur), carol, true)
	root, _, _ := rootedSnapshot(cur, app)
	testing.SetRealm(testing.NewUserRealm(carol))
	attest(cur, app, 1, 10, 4, 3) // identical numbers: co-signs
	uassert.Equal(t, 1, len(History(net, app, 10)))
	AttachRoot(cross(cur), net, app, 10, root)
	testing.SetRealm(testing.NewUserRealm(Admin))
	uassert.AbortsContains(t, cur, "differs from the wallets root", func() { AttachRoot(cross(cur), net, app, 10, hash) })
	uassert.AbortsContains(t, cur, "already has a wallets root", func() { AttachRoot(cross(cur), net, app, 10, root) })
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "or a co-signer", func() { AttachRoot(cross(cur), net, app, 10, root) })
}

// In an address namespace the owner is the team, so organic numbers are
// measured and the realm can qualify without a SetTeam call.
func TestAddressNamespaceOwnerIsTheTeam(cur realm, t *testing.T) {
	own := "gno.land/r/" + alice.String() + "/noteam"
	testing.SetRealm(testing.NewUserRealm(Admin))
	register(cur, own)
	attest(cur, own, 1, 10, 4, 3)
	AttachRoot(cross(cur), net, own, 10, hash)
	uassert.Equal(t, "", Team(net, own))
	ok, why := IsEligible(net, own, 1, 0)
	uassert.True(t, ok, why)
}

// Filling the owner slots with paths that do not exist cannot close the
// registry to attestors, and the admin can raise the cap.
func TestOwnerSlotsCannotLockOutAttestors(cur realm, t *testing.T) {
	used, _ := OwnerSlots()
	testing.SetRealm(testing.NewUserRealm(Admin))
	uassert.AbortsContains(t, cur, "cannot go below", func() { SetOwnerCap(cross(cur), used-1) })
	SetOwnerCap(cross(cur), used+2)

	dave := testutils.TestAddress("dave")
	testing.SetRealm(testing.NewUserRealm(dave))
	mine := func(i int) string { return "gno.land/r/" + dave.String() + "/x" + strconv.Itoa(i) }
	register(cur, mine(1))
	register(cur, mine(2))
	uassert.AbortsContains(t, cur, "ask an attestor", func() { register(cur, mine(3)) })

	// an attestor is not counted and never blocked
	testing.SetRealm(testing.NewUserRealm(Admin))
	register(cur, path("regslots"))
	uassert.True(t, IsRegistered(net, path("regslots")))

	// unregistering frees the owner's slot
	Unregister(cross(cur), net, mine(2))
	testing.SetRealm(testing.NewUserRealm(dave))
	register(cur, mine(3))

	testing.SetRealm(testing.NewUserRealm(Admin))
	SetOwnerCap(cross(cur), 500)
	testing.SetRealm(testing.NewUserRealm(dave))
	register(cur, mine(4))
	uassert.Equal(t, 3, ownedBy(dave))
}

// The per-owner cap also holds after unregistering and registering again.
func TestPerOwnerCountFollowsUnregister(cur realm, t *testing.T) {
	erin := testutils.TestAddress("erin")
	testing.SetRealm(testing.NewUserRealm(erin))
	for i := 0; i < maxPerOwner; i++ {
		register(cur, "gno.land/r/"+erin.String()+"/a"+strconv.Itoa(i))
	}
	uassert.AbortsContains(t, cur, "at most 10 realms", func() { register(cur, "gno.land/r/"+erin.String()+"/b") })
	testing.SetRealm(testing.NewUserRealm(Admin))
	Unregister(cross(cur), net, "gno.land/r/"+erin.String()+"/a0")
	testing.SetRealm(testing.NewUserRealm(erin))
	register(cur, "gno.land/r/"+erin.String()+"/b")
	uassert.Equal(t, maxPerOwner, ownedBy(erin))
}

// A proven dispute is filed even when the free-text cap is full.
func TestProvenDisputeIgnoresTheCap(cur realm, t *testing.T) {
	app := path("regproven")
	testing.SetRealm(testing.NewUserRealm(Admin))
	register(cur, app)
	SetTeam(cross(cur), net, app, bob.String())
	attest(cur, app, 1, 10, 4, 3)
	root, pa, pb := pair(alice.String(), bob.String())
	if bob.String() < alice.String() {
		pb = pa
	}
	AttachRoot(cross(cur), net, app, 10, root)
	for i := 0; i < maxDisputes; i++ {
		testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("syb" + strconv.Itoa(i))))
		Dispute(cross(cur), net, app, 10, "nope")
	}
	ok, why := IsEligible(net, app, 0, 0)
	uassert.True(t, ok, why)
	// the free-text cap is full for everyone but attestors and proofs
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("honest")))
	uassert.AbortsContains(t, cur, "an attestor or a proof (ChallengeTeamWallet) can still dispute it", func() {
		Dispute(cross(cur), net, app, 10, "a real problem")
	})
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("prover")))
	ChallengeTeamWallet(cross(cur), net, app, 10, bob.String(), pb)
	ok, _ = IsEligible(net, app, 0, 0)
	uassert.False(t, ok)
}

// The home page keeps only the top topN of each table, highest first, with
// ties in registry order, whatever order the registry walk meets them in.
func TestLeaderboardKeepsTopN(t *testing.T) {
	for _, order := range []string{"ascending", "descending", "tied"} {
		var r ranked
		for i := 0; i < topN+15; i++ {
			rank := int64(i)
			switch order {
			case "descending":
				rank = int64(topN + 15 - i)
			case "tied":
				rank = 7
			}
			r.add(&Project{Path: strconv.Itoa(i)}, rank)
		}
		uassert.Equal(t, topN, len(r.rows), order)
		for i := 1; i < len(r.ranks); i++ {
			uassert.True(t, r.ranks[i-1] >= r.ranks[i], order)
		}
		switch order {
		case "ascending":
			uassert.Equal(t, int64(topN+14), r.ranks[0])
		case "descending":
			uassert.Equal(t, int64(topN+15), r.ranks[0])
		case "tied":
			uassert.Equal(t, "0", r.rows[0].Path)
			uassert.Equal(t, strconv.Itoa(topN-1), r.rows[topN-1].Path)
		}
	}
}

// The home network is named from the chain ID; a chain Footfall does not know
// is named by its own ID instead of being passed off as Onyx.
func TestNetworkName(t *testing.T) {
	uassert.Equal(t, "mainnet", networkName("gnoland-1"))
	uassert.Equal(t, "onyx", networkName("onyx-1"))
	uassert.Equal(t, "onyx", networkName("dev")) // gno test and gnodev
	uassert.Equal(t, "test12", networkName("test12"))
	uassert.Equal(t, "staging-2", networkName("Staging-2"))
	uassert.Equal(t, "unknown", networkName("a_chain_with_underscores"))
	uassert.Equal(t, "unknown", networkName(""))
	uassert.Equal(t, "onyx", HomeNetwork)
}
