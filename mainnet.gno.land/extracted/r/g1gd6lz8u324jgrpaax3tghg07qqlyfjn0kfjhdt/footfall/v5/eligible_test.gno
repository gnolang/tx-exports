package footfall

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// IsEligible is what money depends on (see the grants realm), so every
// reason it gives is pinned here, one realm per row.

// measure publishes an attestor snapshot of blocks from..to with the given
// organic monthly actives and week-1 retention (NA allowed for either).
func measure(cur realm, p string, from, to, organicMAU, retention int64) {
	users, organicUsers, share := int64(50), int64(45), int64(800)
	if organicMAU == NA {
		organicUsers, share = NA, NA
	}
	Attest(cross(cur), net, p, from, to, "2026-12-15",
		500, users, 20, 40, organicUsers, organicMAU, share, retention, 120,
		"Swap:300:30", "footfall/0.2.0 net=onyx", hash)
}

func eligible(p string, minMAU, minRet int64) (bool, string) { return IsEligible(net, p, minMAU, minRet) }

func TestIsEligibleEveryReason(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(Admin))
	type row struct {
		name   string
		setup  func(p string)
		minMAU int64
		minRet int64
		ok     bool
		reason string
	}
	rows := []row{
		{"unregistered", func(p string) {}, 0, 0, false, "not registered on onyx"},
		{"no-snapshot", func(p string) { register(cur, p) }, 0, 0, false, "no snapshot yet"},
		{"hidden", func(p string) {
			register(cur, p)
			measure(cur, p, 1, 10, 30, 300)
			AttachRoot(cross(cur), net, p, 10, hash)
			Hide(cross(cur), net, p, "spam registration")
		}, 0, 0, false, "hidden from the leaderboard: spam registration"},
		{"team-unknown", func(p string) {
			register(cur, p)
			measure(cur, p, 1, 10, NA, 300)
		}, 0, 0, false, "team not declared, so organic users are unknown"},
		{"below-mau", func(p string) {
			register(cur, p)
			measure(cur, p, 1, 10, 30, 300)
			AttachRoot(cross(cur), net, p, 10, hash)
		}, 31, 0, false, "organic monthly active 30 is below 31"},
		{"retention-unmeasured", func(p string) {
			register(cur, p)
			measure(cur, p, 1, 10, 30, NA)
			AttachRoot(cross(cur), net, p, 10, hash)
		}, 30, 1, false, "week-1 retention is not measured yet"},
		{"retention-below", func(p string) {
			register(cur, p)
			measure(cur, p, 1, 10, 30, 199)
			AttachRoot(cross(cur), net, p, 10, hash)
		}, 30, 200, false, "week-1 retention 19.9% is below 20.0%"},
		{"no-root", func(p string) {
			register(cur, p)
			measure(cur, p, 1, 10, 30, 300)
		}, 30, 300, false, "no wallets root attached to the snapshot ending at block 10"},
		{"attestor-dispute", func(p string) {
			register(cur, p)
			measure(cur, p, 1, 10, 30, 300)
			AttachRoot(cross(cur), net, p, 10, hash)
			Dispute(cross(cur), net, p, 10, "recount gives 12")
		}, 0, 0, false, "the snapshot ending at block 10 has 1 open dispute(s)"},
		{"exactly-at-bar", func(p string) {
			register(cur, p)
			measure(cur, p, 1, 10, 30, 200)
			AttachRoot(cross(cur), net, p, 10, hash)
		}, 30, 200, true, "organic monthly active 30, snapshot ending at block 10"},
	}
	for _, r := range rows {
		p := path("elig-" + r.name)
		testing.SetRealm(testing.NewUserRealm(Admin))
		r.setup(p)
		ok, why := eligible(p, r.minMAU, r.minRet)
		if ok != r.ok || !strings.HasPrefix(why, r.reason) {
			t.Fatalf("%s: got (%v, %q), want (%v, %q...)", r.name, ok, why, r.ok, r.reason)
		}
	}
}

// Numbers an owner publishes about their own realm never qualify, root or
// not; once an attestor measures the realm, its numbers are the ones judged.
func TestSelfReportedNeverQualifies(cur realm, t *testing.T) {
	own := "gno.land/r/" + alice.String() + "/selfpay"
	testing.SetRealm(testing.NewUserRealm(alice))
	register(cur, own)
	measure(cur, own, 1, 10, 30, 300)
	AttachRoot(cross(cur), net, own, 10, hash)
	ok, why := eligible(own, 0, 0)
	uassert.False(t, ok)
	uassert.Equal(t, "only self-reported snapshots: no attestor has measured this realm", why)

	testing.SetRealm(testing.NewUserRealm(Admin))
	measure(cur, own, 11, 20, 8, 300)
	AttachRoot(cross(cur), net, own, 20, hash)
	ok, why = eligible(own, 10, 0)
	uassert.False(t, ok)
	uassert.Equal(t, "organic monthly active 8 is below 10", why)
}

// Free-text disputes from ordinary addresses show on the page but do not
// block a payout: nobody can veto a grant for the price of a transaction.
func TestPlainDisputesDoNotBlock(cur realm, t *testing.T) {
	app := path("elig-plain")
	testing.SetRealm(testing.NewUserRealm(Admin))
	register(cur, app)
	measure(cur, app, 1, 10, 30, 300)
	AttachRoot(cross(cur), net, app, 10, hash)
	testing.SetRealm(testing.NewUserRealm(bob))
	Dispute(cross(cur), net, app, 10, "I think this is inflated")
	ok, _ := eligible(app, 30, 300)
	uassert.True(t, ok)
	uassert.True(t, strings.Contains(Render(net+":"+app), "I think this is inflated"))
}

// An attestor's dispute blocks until the admin dismisses it with a public
// reason; then the same snapshot qualifies again, and the reason stays on
// the page.
func TestDismissedDisputeUnblocks(cur realm, t *testing.T) {
	app := path("elig-dismiss")
	testing.SetRealm(testing.NewUserRealm(Admin))
	register(cur, app)
	measure(cur, app, 1, 10, 30, 300)
	AttachRoot(cross(cur), net, app, 10, hash)
	SetAttestor(cross(cur), bot, true)
	testing.SetRealm(testing.NewUserRealm(bot))
	Dispute(cross(cur), net, app, 10, "my recount gives 12")
	ok, _ := eligible(app, 0, 0)
	uassert.False(t, ok)

	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "", func() { DismissDispute(cross(cur), net, app, 10, 0, "fine") })
	testing.SetRealm(testing.NewUserRealm(Admin))
	uassert.AbortsContains(t, cur, "reason must be", func() { DismissDispute(cross(cur), net, app, 10, 0, "") })
	uassert.AbortsContains(t, cur, "no such dispute", func() { DismissDispute(cross(cur), net, app, 10, 1, "fine") })
	DismissDispute(cross(cur), net, app, 10, 0, "the recount used a shorter window")
	ok, _ = eligible(app, 30, 300)
	uassert.True(t, ok)
	uassert.True(t, strings.Contains(Render(net+":"+app), "Dismissed by the admin: the recount used a shorter window"))
	testing.SetRealm(testing.NewUserRealm(Admin))
	SetAttestor(cross(cur), bot, false)
}

// A dispute proven on-chain blocks the snapshot it proves wrong, and the
// attestor that signed it cannot measure the realm again until the admin
// revokes that snapshot and reinstates it. A newer snapshot from another
// attestor is judged on its own.
func TestNewerSnapshotFromAnotherAttestor(cur realm, t *testing.T) {
	app := path("elig-proven")
	auditor := testutils.TestAddress("auditor")
	testing.SetRealm(testing.NewUserRealm(Admin))
	register(cur, app)
	SetTeam(cross(cur), net, app, alice.String())
	attest(cur, app, 1, 10, 4, 3) // organicMAU 2: alice and bob, wrongly including the team
	root, pa, pb := pair(alice.String(), bob.String())
	if bob.String() < alice.String() {
		pa = pb
	}
	AttachRoot(cross(cur), net, app, 10, root)
	testing.SetRealm(testing.NewUserRealm(bot))
	ChallengeTeamWallet(cross(cur), net, app, 10, alice.String(), pa)
	ok, why := eligible(app, 1, 0)
	uassert.False(t, ok)
	uassert.True(t, strings.Contains(why, "proven on-chain"))

	// the same attestor cannot clear it by measuring again
	testing.SetRealm(testing.NewUserRealm(Admin))
	uassert.AbortsContains(t, cur, "suspended from attesting this realm", func() { measure(cur, app, 11, 20, 1, 300) })

	SetAttestor(cross(cur), auditor, true)
	testing.SetRealm(testing.NewUserRealm(auditor))
	measure(cur, app, 11, 20, 1, 300)
	AttachRoot(cross(cur), net, app, 20, hash)
	ok, why = eligible(app, 1, 0)
	uassert.True(t, ok)
	uassert.Equal(t, "organic monthly active 1, snapshot ending at block 20", why)
	testing.SetRealm(testing.NewUserRealm(Admin))
	SetAttestor(cross(cur), auditor, false)
}

// A minimum of 0 skips its check: an unmeasured retention does not matter
// to a round that does not ask for it.
func TestZeroMinimumSkipsTheCheck(cur realm, t *testing.T) {
	app := path("elig-zero")
	testing.SetRealm(testing.NewUserRealm(Admin))
	register(cur, app)
	measure(cur, app, 1, 10, 0, NA)
	AttachRoot(cross(cur), net, app, 10, EmptyWalletsRoot)
	ok, why := eligible(app, 0, 0)
	uassert.True(t, ok)
	uassert.Equal(t, "organic monthly active 0, snapshot ending at block 10", why)
	ok, _ = eligible(app, 0, 1)
	uassert.False(t, ok)
}
