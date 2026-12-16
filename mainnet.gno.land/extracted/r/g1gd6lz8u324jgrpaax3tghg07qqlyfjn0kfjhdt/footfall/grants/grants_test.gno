package grants

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"

	"gno.land/r/g1gd6lz8u324jgrpaax3tghg07qqlyfjn0kfjhdt/footfall/v5"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	here  = chain.PackageAddress("gno.land/r/g1gd6lz8u324jgrpaax3tghg07qqlyfjn0kfjhdt/footfall/grants")
)

const (
	net  = "onyx"
	hash = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
)

func balance(a address) int64 {
	return banker.NewReadonlyBanker().GetCoins(a).AmountOf("ugnot")
}

// round opens a round asking for 20 organic monthly actives and 20% week-1
// retention, sends 1000 ugnot to the realm and reserves 500 for the round.
func round(cur realm) int {
	testing.SetRealm(testing.NewUserRealm(footfall.Admin))
	id := OpenRound(cross(cur), "Builder retention", 20, 200, 500)
	// balances are reset between tests while the realm's state is not, so
	// cover what earlier tests left reserved
	testing.IssueCoins(here, chain.Coins{{"ugnot", 1000 + reserved}})
	Fund(cross(cur), id, 500)
	return id
}

// measured registers a realm on Footfall, declares its team and publishes an
// attested snapshot, with its wallets root, that ends at the current block,
// after the round opened. It returns the snapshot's end height.
func measured(cur realm, path string, organicMAU, retention int64) int64 {
	testing.SkipHeights(1)
	to := runtime.ChainHeight()
	testing.SetRealm(testing.NewUserRealm(footfall.Admin))
	footfall.Register(cross(cur), net, path)
	footfall.SetTeam(cross(cur), net, path, bob.String())
	footfall.Attest(cross(cur), net, path, 1, to, "2026-12-15",
		100, 40, 10, 30, 35, organicMAU, 800, retention, 100,
		"Swap:100:40", "footfall/0.2.0 net=onyx", hash)
	footfall.AttachRoot(cross(cur), net, path, to, hash)
	return to
}

func enter(cur realm, id int, path string) {
	testing.SetRealm(testing.NewUserRealm(footfall.Admin))
	Enter(cross(cur), id, net, path, alice)
}

func TestClaimPaysARealmFootfallBacks(cur realm, t *testing.T) {
	app := "gno.land/r/demo/paid"
	id := round(cur)
	measured(cur, app, 25, 300)
	enter(cur, id, app)

	ok, why := Check(id, net, app)
	uassert.True(t, ok, why)

	before := balance(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	Claim(cross(cur), id, net, app)
	uassert.Equal(t, before+500, balance(alice))

	// a prize is paid once
	uassert.AbortsContains(t, cur, "already paid", func() { Claim(cross(cur), id, net, app) })
}

func TestDisputeBlocksThePayout(cur realm, t *testing.T) {
	app := "gno.land/r/demo/disputed"
	id := round(cur)
	to := measured(cur, app, 25, 300)
	enter(cur, id, app)

	// a dispute from any address shows on Footfall but cannot veto the payout
	for i := 0; i < 10; i++ {
		testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("sybil" + string(rune('a'+i)))))
		footfall.Dispute(cross(cur), net, app, to, "nope")
	}
	ok, why := Check(id, net, app)
	uassert.True(t, ok, why)

	// one from an attestor blocks it
	testing.SetRealm(testing.NewUserRealm(footfall.Admin))
	footfall.Dispute(cross(cur), net, app, to, "my recount gives 12 organic users")
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "1 open dispute(s) from an attestor", func() { Claim(cross(cur), id, net, app) })

	// once the admin dismisses the objection in public, the claim goes through
	testing.SetRealm(testing.NewUserRealm(footfall.Admin))
	footfall.DismissDispute(cross(cur), net, app, to, 10, "recount used the wrong team list")
	testing.SetRealm(testing.NewUserRealm(alice))
	Claim(cross(cur), id, net, app)
}

func TestBelowTheBarIsRefused(cur realm, t *testing.T) {
	low := "gno.land/r/demo/fewusers"
	id := round(cur)
	measured(cur, low, 8, 300)
	enter(cur, id, low)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "organic monthly active 8 is below 20", func() { Claim(cross(cur), id, net, low) })

	churn := "gno.land/r/demo/churn"
	id = round(cur)
	measured(cur, churn, 25, 50)
	enter(cur, id, churn)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "week-1 retention 5.0% is below 20.0%", func() { Claim(cross(cur), id, net, churn) })
}

func TestSelfReportedNumbersNeverPay(cur realm, t *testing.T) {
	app := "gno.land/r/" + alice.String() + "/selfie"
	id := round(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	footfall.Register(cross(cur), net, app)
	footfall.SetTeam(cross(cur), net, app, bob.String())
	footfall.Attest(cross(cur), net, app, 1, 10, "2026-12-15",
		100, 40, 10, 30, 35, 25, 800, 300, 100, "Swap:100:40", "footfall/0.2.0 net=onyx", hash)
	enter(cur, id, app)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "only self-reported snapshots", func() { Claim(cross(cur), id, net, app) })
}

func TestOnlyThePayoutWalletOrTheRealmClaims(cur realm, t *testing.T) {
	app := "gno.land/r/demo/claimer"
	id := round(cur)
	measured(cur, app, 25, 300)
	enter(cur, id, app)

	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "only the payout wallet or the realm itself", func() { Claim(cross(cur), id, net, app) })
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/other"))
	uassert.AbortsContains(t, cur, "only the payout wallet or the realm itself", func() { Claim(cross(cur), id, net, app) })

	// the realm itself, from its own code, can claim; the prize still goes to alice
	before := balance(alice)
	testing.SetRealm(testing.NewCodeRealm(app))
	Claim(cross(cur), id, net, app)
	uassert.Equal(t, before+500, balance(alice))
}

func TestOnlyTheAdminRunsRounds(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "ownable", func() { OpenRound(cross(cur), "x", 1, 0, 1) })

	testing.SetRealm(testing.NewUserRealm(footfall.Admin))
	id := OpenRound(cross(cur), "Small", 1, 0, 100)
	uassert.AbortsContains(t, cur, "not registered on Footfall", func() {
		Enter(cross(cur), id, net, "gno.land/r/demo/unknown", alice)
	})
	uassert.AbortsContains(t, cur, "name must be", func() { OpenRound(cross(cur), "[x](y)", 1, 0, 1) })

	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "ownable", func() { CloseRound(cross(cur), id) })
	uassert.AbortsContains(t, cur, "ownable", func() { Withdraw(cross(cur), 1) })
}

func TestClosedRoundPaysNothing(cur realm, t *testing.T) {
	app := "gno.land/r/demo/late"
	id := round(cur)
	measured(cur, app, 25, 300)
	enter(cur, id, app)
	testing.SetRealm(testing.NewUserRealm(footfall.Admin))
	CloseRound(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "round is closed", func() { Claim(cross(cur), id, net, app) })
}

func TestEachRoundPaysFromItsOwnReserve(cur realm, t *testing.T) {
	a := "gno.land/r/demo/reserve-a"
	b := "gno.land/r/demo/reserve-b"
	small := round(cur) // reserves 500: one prize
	measured(cur, a, 25, 300)
	measured(cur, b, 25, 300)
	enter(cur, small, a)
	enter(cur, small, b)

	testing.SetRealm(testing.NewUserRealm(alice))
	Claim(cross(cur), small, net, a)
	// the realm still holds GNOT reserved for other rounds, but this round's reserve is spent
	uassert.AbortsContains(t, cur, "this round's reserve is used up", func() { Claim(cross(cur), small, net, b) })

	// the admin cannot reserve money it does not hold, nor take money a round reserved
	testing.SetRealm(testing.NewUserRealm(footfall.Admin))
	id := round(cur)
	free := balance(here) - reservedTotal()
	uassert.AbortsContains(t, cur, "not enough unreserved GNOT", func() { Fund(cross(cur), id, free+1) })
	uassert.AbortsContains(t, cur, "reserved for a round", func() { Withdraw(cross(cur), free+1) })
	Withdraw(cross(cur), free)
	uassert.Equal(t, reservedTotal(), balance(here))

	// closing a round releases what is left of its reserve
	CloseRound(cross(cur), id)
	Withdraw(cross(cur), 500)
}

func reservedTotal() int64 { return reserved }

func TestOldSnapshotsDoNotPay(cur realm, t *testing.T) {
	app := "gno.land/r/demo/stale"
	measured(cur, app, 25, 300) // measured before the round opened
	id := round(cur)
	enter(cur, id, app)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "older than this round", func() { Claim(cross(cur), id, net, app) })
}

func TestTransferAdmin(cur realm, t *testing.T) {
	carol := testutils.TestAddress("carol")
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "ownable", func() { TransferAdmin(cross(cur), bob) })
	testing.SetRealm(testing.NewUserRealm(footfall.Admin))
	TransferAdmin(cross(cur), carol)
	uassert.AbortsContains(t, cur, "ownable", func() { OpenRound(cross(cur), "x", 1, 0, 1) })
	testing.SetRealm(testing.NewUserRealm(carol))
	OpenRound(cross(cur), "Handed over", 1, 0, 1)
	TransferAdmin(cross(cur), footfall.Admin)
}
