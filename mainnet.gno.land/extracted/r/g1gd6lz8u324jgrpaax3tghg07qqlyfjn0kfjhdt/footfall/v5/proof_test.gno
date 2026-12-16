package footfall

import (
	"encoding/hex"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// pair builds the two-wallet tree by hand: sorted leaves, one node on top.
// contract_test.gno checks the same encoding against the Python collector.
func pair(a, b string) (root, proofA, proofB string) {
	if b < a {
		a, b = b, a
	}
	la, lb := LeafHash(a), LeafHash(b)
	return hex.EncodeToString(NodeHash(la, lb)), "r" + hex.EncodeToString(lb), "l" + hex.EncodeToString(la)
}

// a snapshot with organic monthly actives 2, published by the admin
func rootedSnapshot(cur realm, app string) (root, proofAlice, proofBob string) {
	register(cur, app)
	attest(cur, app, 1, 10, 4, 3) // organicMAU = 2
	a, b := alice.String(), bob.String()
	root, pa, pb := pair(a, b)
	if a < b {
		return root, pa, pb
	}
	return root, pb, pa
}

func TestAttachRootRules(cur realm, t *testing.T) {
	app := path("rootrules")
	testing.SetRealm(testing.NewUserRealm(Admin))
	root, _, _ := rootedSnapshot(cur, app)

	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "only the address that published", func() { AttachRoot(cross(cur), net, app, 10, root) })

	testing.SetRealm(testing.NewUserRealm(Admin))
	uassert.AbortsContains(t, cur, "64 lowercase hex", func() { AttachRoot(cross(cur), net, app, 10, "nope") })
	uassert.AbortsContains(t, cur, "the empty root goes with zero", func() { AttachRoot(cross(cur), net, app, 10, EmptyWalletsRoot) })
	uassert.AbortsContains(t, cur, "no snapshot ends at block 9", func() { AttachRoot(cross(cur), net, app, 9, root) })
	AttachRoot(cross(cur), net, app, 10, root)
	uassert.Equal(t, root, SnapshotRoot(net, app, 10))
	uassert.AbortsContains(t, cur, "already has a wallets root", func() { AttachRoot(cross(cur), net, app, 10, root) })

	// organic numbers not measured: there is no wallet set to commit to
	na := path("rootna")
	register(cur, na)
	attestNA(cur, na, 1, 10, 4, 3)
	uassert.AbortsContains(t, cur, "not measured", func() { AttachRoot(cross(cur), net, na, 10, root) })

	// a revoked snapshot takes no root
	rv := path("rootrevoked")
	register(cur, rv)
	attest(cur, rv, 1, 10, 4, 3)
	Revoke(cross(cur), net, rv, 10)
	uassert.AbortsContains(t, cur, "revoked", func() { AttachRoot(cross(cur), net, rv, 10, root) })
}

func TestProveCounted(cur realm, t *testing.T) {
	app := path("prove")
	testing.SetRealm(testing.NewUserRealm(Admin))
	root, pa, pb := rootedSnapshot(cur, app)

	// before a root is attached nothing proves
	uassert.False(t, ProveCounted(net, app, 10, alice.String(), pa))
	AttachRoot(cross(cur), net, app, 10, root)

	uassert.True(t, ProveCounted(net, app, 10, alice.String(), pa))
	uassert.True(t, ProveCounted(net, app, 10, bob.String(), pb))
	// the proof of one wallet does not prove another
	uassert.False(t, ProveCounted(net, app, 10, bot.String(), pa))
	uassert.False(t, ProveCounted(net, app, 10, alice.String(), pb))
	// one changed character, or the sibling on the wrong side, fails
	last := "0"
	if pa[len(pa)-1] == '0' {
		last = "1"
	}
	forged := pa[:len(pa)-1] + last
	uassert.False(t, ProveCounted(net, app, 10, alice.String(), forged))
	uassert.False(t, ProveCounted(net, app, 10, alice.String(), "l"+pa[1:]))
	// malformed proofs answer false instead of panicking
	uassert.False(t, ProveCounted(net, app, 10, alice.String(), "x"+pa[1:]))
	uassert.False(t, ProveCounted(net, app, 10, alice.String(), pa[:30]))
	uassert.False(t, ProveCounted(net, app, 10, alice.String(), strings.Repeat(pa+",", 32)+pa))
	uassert.False(t, ProveCounted(net, app, 10, alice.String(), strings.ToUpper(pa)))
	// wrong height, unknown realm
	uassert.False(t, ProveCounted(net, app, 11, alice.String(), pa))
	uassert.False(t, ProveCounted(net, path("nobody"), 10, alice.String(), pa))
}

// The snapshot declares alice as team, yet counted her as an organic user:
// anyone can prove it, and the realm disputes the snapshot by itself.
func TestChallengeTeamWallet(cur realm, t *testing.T) {
	app := path("challenge")
	testing.SetRealm(testing.NewUserRealm(Admin))
	register(cur, app)
	SetTeam(cross(cur), net, app, alice.String())
	attest(cur, app, 1, 10, 4, 3)
	root, pa, pb := pair(alice.String(), bob.String())
	if bob.String() < alice.String() {
		pa, pb = pb, pa
	}

	testing.SetRealm(testing.NewUserRealm(bot))
	uassert.AbortsContains(t, cur, "no wallets root", func() {
		ChallengeTeamWallet(cross(cur), net, app, 10, alice.String(), pa)
	})
	testing.SetRealm(testing.NewUserRealm(Admin))
	AttachRoot(cross(cur), net, app, 10, root)
	ok, _ := IsEligible(net, app, 1, 0)
	uassert.True(t, ok)

	testing.SetRealm(testing.NewUserRealm(bot))
	// bob is counted, but bob is not the team: counting him is fine
	uassert.AbortsContains(t, cur, "not a team wallet", func() {
		ChallengeTeamWallet(cross(cur), net, app, 10, bob.String(), pb)
	})
	// a proof that does not hold is refused
	uassert.AbortsContains(t, cur, "does not show this wallet", func() {
		ChallengeTeamWallet(cross(cur), net, app, 10, alice.String(), pb)
	})
	ChallengeTeamWallet(cross(cur), net, app, 10, alice.String(), pa)

	s, _ := Latest(net, app)
	uassert.Equal(t, 1, len(s.Disputes))
	uassert.True(t, s.Disputes[0].Proven)
	uassert.Equal(t, bot.String(), s.Disputes[0].By.String())
	ok, reason := IsEligible(net, app, 1, 0)
	uassert.False(t, ok)
	uassert.True(t, strings.Contains(reason, "open dispute"))
	uassert.AbortsContains(t, cur, "already has a proven dispute", func() {
		ChallengeTeamWallet(cross(cur), net, app, 10, alice.String(), pa)
	})

	// the admin cannot dismiss what the code proved; only revoking the snapshot clears it
	testing.SetRealm(testing.NewUserRealm(Admin))
	uassert.AbortsContains(t, cur, "proven on-chain cannot be dismissed", func() {
		DismissDispute(cross(cur), net, app, 10, 0, "looks fine to me")
	})
	page := Render(net + ":" + app)
	uassert.True(t, strings.Contains(page, "Disputed, proven on-chain"))
	uassert.True(t, strings.Contains(page, "Wallets root `"+root+"`"))
}

// The namespace owner is always team, declared or not.
func TestChallengeNamespaceOwner(cur realm, t *testing.T) {
	own := "gno.land/r/" + alice.String() + "/owned"
	testing.SetRealm(testing.NewUserRealm(Admin))
	root, pa, _ := rootedSnapshot(cur, own)
	AttachRoot(cross(cur), net, own, 10, root)

	testing.SetRealm(testing.NewUserRealm(bob))
	ChallengeTeamWallet(cross(cur), net, own, 10, alice.String(), pa)
	s, _ := Latest(net, own)
	uassert.True(t, s.Disputes[0].Proven)
}

// The on-chain path: a root attached to a snapshot proves every counted wallet
// through ProveCounted, for an odd-sized set built with Root and Proof. The
// tree itself is tested in walletset_test.gno.
func TestProveCountedOddTree(cur realm, t *testing.T) {
	app := path("oddtree")
	testing.SetRealm(testing.NewUserRealm(Admin))
	register(cur, app)
	attest(cur, app, 1, 10, 8, 6) // organicMAU = 5
	ws := []string{"g1e", "g1a", "g1d", "g1b", "g1c"}
	root := Root(ws)
	AttachRoot(cross(cur), net, app, 10, root)
	for _, w := range ws {
		proof, ok := Proof(ws, w)
		uassert.True(t, ok)
		uassert.True(t, ProveCounted(net, app, 10, w, proof))
	}
	proof, _ := Proof(ws, "g1a")
	uassert.False(t, ProveCounted(net, app, 10, "g1outsider", proof))
	// the realm's empty-set root is the tree's
	uassert.Equal(t, EmptyRoot, EmptyWalletsRoot)
}

// A proof that catches a snapshot suspends every address that signed it on
// that realm: the attestor cannot clear the proven dispute by publishing a
// newer snapshot, and the admin must revoke the caught snapshot before it can
// reinstate anyone.
func TestProvenDisputeSuspendsSigners(cur realm, t *testing.T) {
	app := path("suspend")
	cosigner := testutils.TestAddress("cosigner")
	testing.SetRealm(testing.NewUserRealm(Admin))
	SetAttestor(cross(cur), cosigner, true)
	register(cur, app)
	SetTeam(cross(cur), net, app, alice.String())
	attest(cur, app, 1, 10, 4, 3)
	testing.SetRealm(testing.NewUserRealm(cosigner))
	attest(cur, app, 1, 10, 4, 3) // identical numbers: co-signs
	root, pa, pb := pair(alice.String(), bob.String())
	if bob.String() < alice.String() {
		pa = pb
	}
	testing.SetRealm(testing.NewUserRealm(Admin))
	AttachRoot(cross(cur), net, app, 10, root)
	uassert.False(t, IsSuspended(net, app, Admin))

	testing.SetRealm(testing.NewUserRealm(bot))
	ChallengeTeamWallet(cross(cur), net, app, 10, alice.String(), pa)
	uassert.True(t, IsSuspended(net, app, Admin))
	uassert.True(t, IsSuspended(net, app, cosigner))
	uassert.False(t, IsSuspended(net, app, bot))
	// the suspension is per realm
	uassert.False(t, IsSuspended(net, path("other-realm"), Admin))

	// neither signer can publish a newer snapshot of this realm
	testing.SetRealm(testing.NewUserRealm(Admin))
	uassert.AbortsContains(t, cur, "suspended from attesting this realm", func() { attest(cur, app, 11, 20, 4, 3) })
	testing.SetRealm(testing.NewUserRealm(cosigner))
	uassert.AbortsContains(t, cur, "suspended from attesting this realm", func() { attest(cur, app, 11, 20, 4, 3) })

	// only the admin reinstates, with a reason, and only after the revoke
	testing.SetRealm(testing.NewUserRealm(bot))
	uassert.AbortsContains(t, cur, "caller is not owner", func() { Reinstate(cross(cur), net, app, Admin, "please") })
	testing.SetRealm(testing.NewUserRealm(Admin))
	uassert.AbortsContains(t, cur, "reason must be", func() { Reinstate(cross(cur), net, app, Admin, "") })
	uassert.AbortsContains(t, cur, "not suspended", func() { Reinstate(cross(cur), net, app, bot, "never was") })
	uassert.AbortsContains(t, cur, "revoke the snapshot ending at block 10 first", func() {
		Reinstate(cross(cur), net, app, Admin, "rechecked")
	})
	Revoke(cross(cur), net, app, 10)
	Reinstate(cross(cur), net, app, Admin, "snapshot 10 revoked")
	uassert.False(t, IsSuspended(net, app, Admin))
	uassert.True(t, IsSuspended(net, app, cosigner)) // each signer is reinstated on its own
	attest(cur, app, 11, 20, 4, 3)
	page := Render(net + ":" + app)
	uassert.True(t, strings.Contains(page, "**Attestor suspended**"))
	uassert.True(t, strings.Contains(page, "when the admin reinstated it: snapshot 10 revoked"))
	uassert.True(t, strings.Contains(page, "until the admin revokes that snapshot and reinstates it"))
	SetAttestor(cross(cur), cosigner, false)
}

// A suspended attestor's newer snapshot, published before the proof landed on
// an older one, does not back a payout either.
func TestSuspendedAttestorsLatestIsNotEligible(cur realm, t *testing.T) {
	app := path("suspendlatest")
	testing.SetRealm(testing.NewUserRealm(Admin))
	register(cur, app)
	SetTeam(cross(cur), net, app, alice.String())
	attest(cur, app, 1, 10, 4, 3)
	root, pa, pb := pair(alice.String(), bob.String())
	if bob.String() < alice.String() {
		pa = pb
	}
	AttachRoot(cross(cur), net, app, 10, root)
	attest(cur, app, 11, 20, 4, 3)
	AttachRoot(cross(cur), net, app, 20, root)
	ok, _ := IsEligible(net, app, 1, 0)
	uassert.True(t, ok)

	testing.SetRealm(testing.NewUserRealm(bot))
	ChallengeTeamWallet(cross(cur), net, app, 10, alice.String(), pa)
	ok, reason := IsEligible(net, app, 1, 0)
	uassert.False(t, ok)
	uassert.Equal(t, "the attestor of the snapshot ending at block 20 is suspended on this realm after a proven dispute", reason)
}
