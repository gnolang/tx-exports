package footfall

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	bot   = testutils.TestAddress("bot")
)

const (
	net  = "onyx"
	hash = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
)

// testing.SetRealm applies to the calling frame, so it is called in each test body.
// each test uses its own realm path, so tests do not depend on each other
func path(name string) string { return "gno.land/r/demo/" + name }

func register(cur realm, p string) { Register(cross(cur), net, p) }

func attest(cur realm, p string, from, to, users, mau int64) {
	Attest(cross(cur), net, p, from, to, "2026-12-15",
		1000, users, mau/2, mau, users-1, mau-1, 900, 420, 120,
		"Swap:700:30,Deposit:300:12", "footfall/0.2.0 net=onyx", hash)
}

func TestRegisterPermissions(cur realm, t *testing.T) {
	app := path("reg")
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "only an attestor or the namespace owner", func() { register(cur, app) })

	// a namespace owner can register realms under their own address namespace
	own := "gno.land/r/" + alice.String() + "/app"
	testing.SetRealm(testing.NewUserRealm(alice))
	register(cur, own)
	uassert.True(t, IsRegistered(net, own))
	// but not on another network
	uassert.AbortsContains(t, cur, "only an attestor", func() { Register(cross(cur), "mainnet", own) })

	testing.SetRealm(testing.NewUserRealm(Admin))
	register(cur, app)
	uassert.True(t, IsRegistered(net, app))
	uassert.AbortsWithMessage(t, cur, "already registered: onyx:"+app, func() { register(cur, app) })
	uassert.AbortsWithMessage(t, cur, "path must start with gno.land/r/", func() { register(cur, "gno.land/p/demo/x") })
	uassert.AbortsWithMessage(t, cur, "path must include a namespace and a name", func() { register(cur, "gno.land/r/x") })
	uassert.AbortsWithMessage(t, cur, "invalid characters in path", func() { register(cur, "gno.land/r/a/b|c") })
	uassert.AbortsWithMessage(t, cur, "network must be lowercase letters, digits or -", func() { Register(cross(cur), "Main Net", app) })

	// the same path on another network is a different project
	Register(cross(cur), "mainnet", app)
	uassert.True(t, IsRegistered("mainnet", app))
}

// A realm speaks for itself: called from its own code, it can register and
// declare its team even under a named namespace, and nobody else can.
func TestRealmDeclaresItself(cur realm, t *testing.T) {
	app := "gno.land/r/gnoswap/selfdeclared"
	other := "gno.land/r/evil/app"

	// another realm cannot register or set the team of a realm it is not
	testing.SetRealm(testing.NewCodeRealm(other))
	uassert.AbortsContains(t, cur, "only an attestor or the namespace owner", func() { register(cur, app) })

	testing.SetRealm(testing.NewCodeRealm(app))
	register(cur, app)
	uassert.True(t, IsRegistered(net, app))
	// not on another network: a realm only speaks for itself where it lives
	uassert.AbortsContains(t, cur, "only an attestor", func() { Register(cross(cur), "mainnet", app) })
	SetTeam(cross(cur), net, app, bob.String())
	uassert.Equal(t, bob.String(), Team(net, app))

	testing.SetRealm(testing.NewCodeRealm(other))
	uassert.AbortsContains(t, cur, "only an attestor or the namespace owner", func() {
		SetTeam(cross(cur), net, app, alice.String())
	})
	// once the realm declared its team, an attestor cannot overwrite it
	testing.SetRealm(testing.NewUserRealm(Admin))
	uassert.AbortsContains(t, cur, "only the owner can change it", func() {
		SetTeam(cross(cur), net, app, alice.String())
	})
	uassert.Equal(t, bob.String(), Team(net, app))
}

func TestAttestPermissions(cur realm, t *testing.T) {
	app := path("perm")
	testing.SetRealm(testing.NewUserRealm(Admin))
	register(cur, app)

	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "only an attestor or the namespace owner", func() { attest(cur, app, 1, 10, 40, 20) })

	testing.SetRealm(testing.NewUserRealm(Admin))
	attest(cur, app, 1, 10, 40, 20)
	s, ok := Latest(net, app)
	uassert.True(t, ok)
	uassert.Equal(t, int64(40), s.Users)
	uassert.Equal(t, Admin, s.Attestor)

	SetAttestor(cross(cur), bot, true)
	uassert.True(t, IsAttestor(bot))
	testing.SetRealm(testing.NewUserRealm(bot))
	attest(cur, app, 11, 20, 55, 30)
	s, _ = Latest(net, app)
	uassert.Equal(t, int64(55), s.Users)
	uassert.Equal(t, bot, s.Attestor)

	uassert.AbortsContains(t, cur, "caller is not owner", func() { SetAttestor(cross(cur), bob, true) })
	testing.SetRealm(testing.NewUserRealm(Admin))
	SetAttestor(cross(cur), bot, false)
	uassert.False(t, IsAttestor(bot))
}

func TestAttestValidation(cur realm, t *testing.T) {
	app := path("valid")
	testing.SetRealm(testing.NewUserRealm(Admin))
	register(cur, app)
	attest(cur, app, 1, 10, 5, 4)

	bad := func(msg string, fn func()) { uassert.AbortsWithMessage(t, cur, msg, fn) }
	bad("not registered: onyx:gno.land/r/demo/none", func() {
		Attest(cross(cur), net, path("none"), 1, 2, "2026-12-15", 1, 1, 1, 1, 1, 1, 0, 0, 0, "", "", hash)
	})
	bad("snapshot must end after the previous one", func() {
		Attest(cross(cur), net, app, 2, 10, "2026-12-15", 10, 5, 1, 1, 1, 1, 0, 0, 0, "", "", hash)
	})
	bad("inconsistent counts", func() {
		Attest(cross(cur), net, app, 11, 12, "2026-12-15", 10, 50, 1, 1, 1, 1, 0, 0, 0, "", "", hash)
	})
	bad("inconsistent counts", func() { // wau > mau
		Attest(cross(cur), net, app, 11, 12, "2026-12-15", 10, 5, 4, 3, 1, 1, 0, 0, 0, "", "", hash)
	})
	bad("inconsistent organic counts", func() { // one NA, the other not
		Attest(cross(cur), net, app, 11, 12, "2026-12-15", 10, 5, 1, 1, NA, 1, 0, 0, 0, "", "", hash)
	})
	bad("ratios are permille, 0 to 1000, or NA", func() {
		Attest(cross(cur), net, app, 11, 12, "2026-12-15", 10, 5, 1, 1, 1, 1, 1001, 0, 0, "", "", hash)
	})
	bad("date must be YYYY-MM-DD", func() {
		Attest(cross(cur), net, app, 11, 12, "2026-1a-15", 10, 5, 1, 1, 1, 1, 0, 0, 0, "", "", hash)
	})
	bad("invalid characters in topFuncs or method", func() {
		Attest(cross(cur), net, app, 11, 12, "2026-12-15", 10, 5, 1, 1, 1, 1, 0, 0, 0, "[x](y)", "", hash)
	})
	bad("dataHash must be 64 lowercase hex characters", func() {
		Attest(cross(cur), net, app, 11, 12, "2026-12-15", 10, 5, 1, 1, 1, 1, 0, 0, 0, "", "", "abc")
	})
	bad("block range ends in the future", func() {
		Attest(cross(cur), net, app, 11, 1<<40, "2026-12-15", 10, 5, 1, 1, 1, 1, 0, 0, 0, "", "", hash)
	})

	// NA is accepted for organic counts and ratios
	Attest(cross(cur), net, app, 11, 12, "2026-12-16", 10, 5, 1, 1, NA, NA, NA, NA, 200, "", "", hash)
	s, _ := Latest(net, app)
	uassert.Equal(t, int64(NA), s.RetentionW1)
}

func TestTeam(cur realm, t *testing.T) {
	own := "gno.land/r/" + alice.String() + "/team"
	testing.SetRealm(testing.NewUserRealm(alice))
	register(cur, own)
	SetTeam(cross(cur), net, own, " "+bob.String()+" , "+bot.String())
	uassert.Equal(t, bob.String()+","+bot.String(), Team(net, own))

	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "only an attestor or the namespace owner", func() { SetTeam(cross(cur), net, own, "") })
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "invalid address", func() { SetTeam(cross(cur), net, own, "nope") })
}

func TestDisputeAndRevoke(cur realm, t *testing.T) {
	app := path("dispute")
	testing.SetRealm(testing.NewUserRealm(Admin))
	register(cur, app)
	attest(cur, app, 1, 10, 5, 4)
	attest(cur, app, 11, 20, 8, 6)

	testing.SetRealm(testing.NewUserRealm(bob))
	Dispute(cross(cur), net, app, 20, "recomputed hash differs")
	uassert.AbortsContains(t, cur, "no snapshot ends at block 15", func() { Dispute(cross(cur), net, app, 15, "x") })
	uassert.AbortsContains(t, cur, "reason must be", func() { Dispute(cross(cur), net, app, 20, "") })
	uassert.AbortsContains(t, cur, "caller is not owner", func() { Revoke(cross(cur), net, app, 20) })

	testing.SetRealm(testing.NewUserRealm(Admin))
	Revoke(cross(cur), net, app, 20)
	s, _ := Latest(net, app)
	uassert.Equal(t, int64(10), s.ToHeight) // latest skips the revoked one
	uassert.True(t, strings.HasSuffix(SnapshotLine(net, app, 20), " true"))

	page := Render(net + ":" + app)
	uassert.True(t, strings.Contains(page, "revoked"))
	uassert.True(t, strings.Contains(page, "recomputed hash differs"))
}

func TestSnapshotLine(cur realm, t *testing.T) {
	app := path("line")
	testing.SetRealm(testing.NewUserRealm(Admin))
	register(cur, app)
	attest(cur, app, 1, 10, 5, 4)
	uassert.Equal(t, "1 10 1000 5 2 4 4 3 900 420 120 "+hash+" false", SnapshotLine(net, app, 10))
}

func TestHistoryAndCap(cur realm, t *testing.T) {
	app := path("cap")
	testing.SkipHeights(1000) // the snapshots below end up to block ~630
	testing.SetRealm(testing.NewUserRealm(Admin))
	register(cur, app)
	from := int64(1)
	for i := 0; i < MaxSnapshots+5; i++ {
		attest(cur, app, from, from+10, int64(10+i), 8)
		from += 11
	}
	h := History(net, app, 1000)
	uassert.Equal(t, MaxSnapshots, len(h))
	uassert.Equal(t, int64(10+MaxSnapshots+4), h[len(h)-1].Users)
	uassert.Equal(t, 3, len(History(net, app, 3)))
}

func TestRenderAndBadge(cur realm, t *testing.T) {
	app := path("render")
	testing.SetRealm(testing.NewUserRealm(Admin))
	register(cur, app)
	attest(cur, app, 1, 10, 50, 20)
	attest(cur, app, 11, 20, 60, 30)

	home := Render("")
	uassert.True(t, strings.Contains(home, "# Footfall"))
	uassert.True(t, strings.Contains(home, "onyx:"+app))

	page := Render(net + ":" + app)
	uassert.True(t, strings.Contains(page, "## Latest (2026-12-15)"))
	uassert.True(t, strings.Contains(page, "| Organic share of calls | 90.0% |"))
	uassert.True(t, strings.Contains(page, "| `Swap` | 700 | 30 |"))
	uassert.True(t, strings.Contains(page, "▲ +10"))
	uassert.True(t, strings.Contains(page, hash))

	uassert.True(t, strings.Contains(Render("onyx:gno.land/r/x/unknown"), "is not registered"))
	uassert.Equal(t, "Footfall: **30** monthly active (**29** organic), **1,000** calls, **42.0%** come back, as of 2026-12-15, blocks 11 to 20", Badge(app))
	uassert.Equal(t, "Footfall: no data yet", Badge("gno.land/r/x/unknown"))
}

func TestFormat(t *testing.T) {
	uassert.Equal(t, "1,234,567", fmtInt(1234567))
	uassert.Equal(t, "0", fmtInt(0))
	uassert.Equal(t, "42.5%", fmtPermille(425))
	uassert.Equal(t, "n/a", fmtRatio(NA))
	uassert.Equal(t, "n/a", fmtCount(NA))
}

func TestWarnings(t *testing.T) {
	uassert.Equal(t, "", warnings(Snapshot{Calls: 100, Users: 50, OrganicShare: 900, Top1Share: 100}))
	uassert.Equal(t, "", warnings(Snapshot{Calls: 100, Users: 50, OrganicShare: NA, Top1Share: 100}))
	w := warnings(Snapshot{Calls: 100000, Users: 3, OrganicShare: 100, Top1Share: 800})
	uassert.True(t, strings.Contains(w, "One wallet makes 80.0%"))
	uassert.True(t, strings.Contains(w, "team or wallets it funded"))
	uassert.True(t, strings.Contains(w, "automated traffic"))
}

func TestOtherNetworkHeights(cur realm, t *testing.T) {
	// mainnet heights run ahead of this chain: they are not checked against it
	app := path("main")
	testing.SetRealm(testing.NewUserRealm(Admin))
	Register(cross(cur), "mainnet", app)
	Attest(cross(cur), "mainnet", app, 1425000, 2286000, "2026-12-14",
		1177, 194, 60, 150, NA, NA, NA, NA, 80, "SwapRoute:900:150", "footfall/0.2.0 net=mainnet", hash)
	uassert.Equal(t, "1425000 2286000 1177 194 60 150 -1 -1 -1 -1 80 "+hash+" false",
		SnapshotLine("mainnet", app, 2286000))
	uassert.True(t, strings.Contains(BadgeOn("mainnet", app), "**150** monthly active"))
	// on this chain, a range that ends in the future is refused
	register(cur, app)
	uassert.AbortsContains(t, cur, "future", func() { attest(cur, app, 1, 999999999, 5, 4) })
}

func attestNA(cur realm, p string, from, to, users, mau int64) {
	Attest(cross(cur), net, p, from, to, "2026-12-15",
		1000, users, mau/2, mau, NA, NA, NA, 420, 120,
		"Swap:700:30", "footfall/0.2.0 net=onyx team=0:e3b0c44298fc", hash)
}

func TestRankingSplit(cur realm, t *testing.T) {
	big, small := path("rank-big"), path("rank-small")
	testing.SetRealm(testing.NewUserRealm(Admin))
	register(cur, big)
	register(cur, small)
	attestNA(cur, big, 1, 10, 200, 100) // 100 monthly active, team unknown
	attest(cur, small, 1, 10, 6, 5)     // 5 monthly active, 4 organic

	home := Render("")
	iSmall := strings.Index(home, "onyx:"+small)
	iBig := strings.Index(home, "onyx:"+big)
	split := strings.Index(home, "## Team not declared")
	// a realm with a known team ranks above a bigger one whose team is unknown
	uassert.True(t, iSmall > 0 && iSmall < split && split < iBig)
	uassert.True(t, strings.Contains(home, "Footfall: **"))
}

func TestDisputeOncePerAddress(cur realm, t *testing.T) {
	app := path("dispute-once")
	testing.SetRealm(testing.NewUserRealm(Admin))
	register(cur, app)
	attest(cur, app, 1, 10, 5, 4)

	testing.SetRealm(testing.NewUserRealm(bob))
	Dispute(cross(cur), net, app, 10, "users differ")
	uassert.AbortsContains(t, cur, "one dispute per address", func() { Dispute(cross(cur), net, app, 10, "again") })
	uassert.True(t, strings.Contains(Render(""), "⚑ 1"))
}

func TestTeamRules(cur realm, t *testing.T) {
	own := "gno.land/r/" + alice.String() + "/rules"
	testing.SetRealm(testing.NewUserRealm(alice))
	register(cur, own)
	SetTeam(cross(cur), net, own, bob.String()+","+bob.String())
	uassert.Equal(t, bob.String(), Team(net, own)) // duplicates dropped

	// the owner declared it, so an attestor cannot overwrite it
	testing.SetRealm(testing.NewUserRealm(Admin))
	uassert.AbortsContains(t, cur, "only the owner can change it", func() { SetTeam(cross(cur), net, own, "") })

	// for an address namespace without a team, the page names the owner as the team
	bare := "gno.land/r/" + alice.String() + "/bare"
	testing.SetRealm(testing.NewUserRealm(alice))
	register(cur, bare)
	testing.SetRealm(testing.NewUserRealm(Admin))
	attest(cur, bare, 1, 10, 5, 4)
	uassert.True(t, strings.Contains(Render(net+":"+bare), "the namespace owner `"+alice.String()+"` counts as the team"))
}

func TestAttestRules(cur realm, t *testing.T) {
	app := path("rules")
	testing.SetRealm(testing.NewUserRealm(Admin))
	register(cur, app)
	uassert.AbortsContains(t, cur, "date must be", func() {
		Attest(cross(cur), net, app, 1, 10, "2026-13-01", 10, 5, 2, 4, 4, 3, 900, 420, 120, "", "m", hash)
	})
	uassert.AbortsContains(t, cur, "inconsistent organic counts", func() {
		Attest(cross(cur), net, app, 1, 10, "2026-12-15", 10, 5, 2, 4, 4, 3, NA, 420, 120, "", "m", hash)
	})
	uassert.AbortsContains(t, cur, "inconsistent counts", func() {
		Attest(cross(cur), net, app, 1, 10, "2026-12-15", 0, 0, 0, 0, NA, NA, NA, NA, 100, "", "m", hash)
	})
	attest(cur, app, 1, 10, 5, 4)
	uassert.Equal(t, "footfall/0.2.0 net=onyx", SnapshotMethod(net, app, 10))
}

func TestRegisterCap(cur realm, t *testing.T) {
	carol := testutils.TestAddress("carol")
	testing.SetRealm(testing.NewUserRealm(carol))
	for i := 0; i < 10; i++ {
		register(cur, "gno.land/r/"+carol.String()+"/app"+strconv.Itoa(i))
	}
	uassert.AbortsContains(t, cur, "at most 10 realms", func() { register(cur, "gno.land/r/"+carol.String()+"/app10") })
}

func TestConfirm(cur realm, t *testing.T) {
	app := path("confirm")
	testing.SetRealm(testing.NewUserRealm(Admin))
	register(cur, app)
	attest(cur, app, 1, 10, 5, 4)
	uassert.AbortsContains(t, cur, "cannot confirm this snapshot", func() { Confirm(cross(cur), net, app, 10, hash) })

	testing.SetRealm(testing.NewUserRealm(bob))
	other := "ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff"
	uassert.AbortsContains(t, cur, "hash does not match", func() { Confirm(cross(cur), net, app, 10, other) })
	Confirm(cross(cur), net, app, 10, hash)
	uassert.AbortsContains(t, cur, "already confirmed", func() { Confirm(cross(cur), net, app, 10, hash) })
	page := Render(net + ":" + app)
	uassert.True(t, strings.Contains(page, "| Confirmations (outside the team) | 1 |"))
	uassert.True(t, strings.Contains(page, "not a proof"))
	uassert.False(t, strings.Contains(page, "Confirm(\"")) // the page never hands out a ready-made Confirm
	uassert.True(t, strings.Contains(Render(""), "✓ 1"))
	uassert.AbortsContains(t, cur, "no markdown or links", func() { Dispute(cross(cur), net, app, 10, "see https://x.y") })
}

func TestRevokedSnapshotCanBeReplaced(cur realm, t *testing.T) {
	app := path("replace")
	testing.SetRealm(testing.NewUserRealm(Admin))
	register(cur, app)
	attest(cur, app, 1, 10, 5, 4)
	attest(cur, app, 11, 20, 8, 6)
	Revoke(cross(cur), net, app, 20)
	attest(cur, app, 11, 20, 9, 7) // the corrected snapshot for the same range
	s, _ := Latest(net, app)
	uassert.Equal(t, int64(20), s.ToHeight)
	uassert.Equal(t, int64(7), s.MAU)
	uassert.AbortsContains(t, cur, "must end after", func() { attest(cur, app, 12, 20, 9, 7) })
}

func TestSelfReported(cur realm, t *testing.T) {
	own := "gno.land/r/" + alice.String() + "/selfie"
	testing.SetRealm(testing.NewUserRealm(alice))
	register(cur, own)
	SetTeam(cross(cur), net, own, bob.String())
	attest(cur, own, 1, 10, 5, 4)
	s, _ := Latest(net, own)
	uassert.True(t, s.SelfReported)
	uassert.Equal(t, bob.String(), SnapshotTeam(net, own, 10))
	uassert.True(t, strings.HasSuffix(BadgeOn(net, own), ", self-reported"))
	uassert.True(t, strings.Contains(Render(net+":"+own), "(self-reported)"))

	// the team stored in the snapshot does not move when the team changes later
	SetTeam(cross(cur), net, own, bot.String())
	uassert.Equal(t, bob.String(), SnapshotTeam(net, own, 10))

	// the attestor can now confirm a self-reported snapshot
	testing.SetRealm(testing.NewUserRealm(Admin))
	Confirm(cross(cur), net, own, 10, hash)

	// someone else's namespace: no
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "only an attestor or the namespace owner", func() { attest(cur, own, 11, 20, 5, 4) })
}

func TestHide(cur realm, t *testing.T) {
	app := path("hidden")
	testing.SetRealm(testing.NewUserRealm(Admin))
	register(cur, app)
	attest(cur, app, 1, 10, 5, 4)
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "caller is not owner", func() { Hide(cross(cur), net, app, "spam") })
	testing.SetRealm(testing.NewUserRealm(Admin))
	Hide(cross(cur), net, app, "registered by mistake")
	uassert.False(t, strings.Contains(Render(""), "onyx:"+app))
	uassert.True(t, strings.Contains(Render(net+":"+app), "Hidden from the leaderboard by the admin: registered by mistake"))
	_, ok := Latest(net, app) // history stays readable
	uassert.True(t, ok)
	Hide(cross(cur), net, app, "")
	uassert.True(t, strings.Contains(Render(""), "onyx:"+app))
}

func TestDismissDispute(cur realm, t *testing.T) {
	app := path("dismiss")
	testing.SetRealm(testing.NewUserRealm(Admin))
	register(cur, app)
	attest(cur, app, 1, 10, 5, 4)
	for i := 0; i < 10; i++ {
		testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("spam" + strconv.Itoa(i))))
		Dispute(cross(cur), net, app, 10, "junk")
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "too many open disputes", func() { Dispute(cross(cur), net, app, 10, "real issue") })

	testing.SetRealm(testing.NewUserRealm(Admin))
	DismissDispute(cross(cur), net, app, 10, 0, "no reason given")
	testing.SetRealm(testing.NewUserRealm(bob))
	Dispute(cross(cur), net, app, 10, "real issue") // a slot is free again
	page := Render(net + ":" + app)
	uassert.True(t, strings.Contains(page, "Dismissed by the admin: no reason given"))
	uassert.True(t, strings.Contains(page, "real issue"))
}

func TestSelfReportedCannotGameTheRanking(cur realm, t *testing.T) {
	own := "gno.land/r/" + alice.String() + "/brag"
	testing.SetRealm(testing.NewUserRealm(alice))
	register(cur, own)
	attest(cur, own, 1, 10, 900, 800) // a big self-reported number
	home := Render("")
	iSelf := strings.Index(home, "## Self-reported")
	uassert.True(t, iSelf > 0 && strings.Index(home, "onyx:"+own) > iSelf)

	// the owner and its team cannot confirm it
	uassert.AbortsContains(t, cur, "cannot confirm", func() { Confirm(cross(cur), net, own, 10, hash) })

	// once the attestor measures it, the owner cannot self-report any more
	testing.SetRealm(testing.NewUserRealm(Admin))
	attest(cur, own, 11, 20, 50, 40)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "self-reported snapshots are closed", func() { attest(cur, own, 21, 30, 5, 4) })
}

func TestMilestones(cur realm, t *testing.T) {
	app := path("milestone")
	testing.SetRealm(testing.NewUserRealm(Admin))
	register(cur, app)
	attest(cur, app, 1, 10, 60, 25) // helper: organic users = mau-1, organic share 90%
	page := Render(net + ":" + app)
	uassert.True(t, strings.Contains(page, "## Milestone check"))
	uassert.True(t, strings.Contains(page, "| Direct calls to the realm | 900 | met 500 | not yet 1,500 |"))
	uassert.True(t, strings.Contains(page, "| Runs on mainnet | no |"))
}

func TestCoAttest(cur realm, t *testing.T) {
	app := path("coattest")
	second := testutils.TestAddress("second")
	testing.SetRealm(testing.NewUserRealm(Admin))
	SetAttestor(cross(cur), second, true)
	register(cur, app)
	attest(cur, app, 1, 10, 5, 4)

	testing.SetRealm(testing.NewUserRealm(second))
	uassert.AbortsContains(t, cur, "differs from the published snapshot", func() { attest(cur, app, 1, 10, 6, 4) })
	attest(cur, app, 1, 10, 5, 4) // identical: co-signs, no second snapshot
	uassert.Equal(t, 1, len(History(net, app, 10)))
	uassert.AbortsContains(t, cur, "already attested", func() { attest(cur, app, 1, 10, 5, 4) })
	uassert.AbortsContains(t, cur, "cannot confirm", func() { Confirm(cross(cur), net, app, 10, hash) })
	uassert.True(t, strings.Contains(Render(net+":"+app), "co-attested by `"+second.String()+"`"))
	uassert.True(t, strings.Contains(Render(""), " +1"))
}

// Filling the history with new snapshots never erases an open objection: the
// oldest undisputed snapshot goes first.
func TestDisputedSnapshotSurvivesEviction(cur realm, t *testing.T) {
	app := path("evict")
	testing.SkipHeights(1000)
	testing.SetRealm(testing.NewUserRealm(Admin))
	register(cur, app)
	attest(cur, app, 1, 10, 5, 4)
	testing.SetRealm(testing.NewUserRealm(bob))
	Dispute(cross(cur), net, app, 10, "users differ")

	testing.SetRealm(testing.NewUserRealm(Admin))
	from := int64(11)
	for i := 0; i < MaxSnapshots+3; i++ {
		attest(cur, app, from, from+10, 5, 4)
		from += 11
	}
	h := History(net, app, 1000)
	uassert.Equal(t, MaxSnapshots, len(h))
	uassert.Equal(t, int64(10), h[0].ToHeight)
	uassert.Equal(t, 1, activeDisputes(h[0]))
	uassert.True(t, strings.Contains(Render(net+":"+app), "users differ"))
}

// A self-reported snapshot can neither block the attestor nor be raced by it,
// and an owner cannot flood the history with tiny ranges.
func TestSelfReportCannotBlockAttestor(cur realm, t *testing.T) {
	own := "gno.land/r/" + alice.String() + "/blocker"
	testing.SkipHeights(30000)
	testing.SetRealm(testing.NewUserRealm(alice))
	register(cur, own)
	attest(cur, own, 1, 20000, 5, 4)
	uassert.AbortsContains(t, cur, "at least 10000 blocks after", func() { attest(cur, own, 20001, 25000, 5, 4) })

	testing.SetRealm(testing.NewUserRealm(Admin))
	// the same end height is the self-reported snapshot's key: pick another
	uassert.AbortsContains(t, cur, "a self-reported snapshot ends at this height", func() { attest(cur, own, 1, 20000, 6, 4) })
	// a range that ends before the self-reported one lands, in height order
	attest(cur, own, 1, 15000, 6, 4)
	h := History(net, own, 10)
	uassert.Equal(t, 2, len(h))
	uassert.Equal(t, int64(15000), h[0].ToHeight)
	uassert.False(t, h[0].SelfReported)
	uassert.True(t, h[1].SelfReported)
	// and the owner's series is closed from now on
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "self-reported snapshots are closed", func() { attest(cur, own, 20001, 30000, 5, 4) })
}

func TestUnregister(cur realm, t *testing.T) {
	empty, used := path("typo"), path("used")
	testing.SetRealm(testing.NewUserRealm(Admin))
	register(cur, empty)
	register(cur, used)
	attest(cur, used, 1, 10, 5, 4)

	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "caller is not owner", func() { Unregister(cross(cur), net, empty) })

	testing.SetRealm(testing.NewUserRealm(Admin))
	Unregister(cross(cur), net, empty)
	uassert.False(t, IsRegistered(net, empty))
	uassert.AbortsContains(t, cur, "use Hide instead", func() { Unregister(cross(cur), net, used) })
}

// The measured realm cannot confirm its own numbers from its code.
func TestRealmCannotConfirmItself(cur realm, t *testing.T) {
	app := "gno.land/r/gnoswap/selfconfirm"
	testing.SetRealm(testing.NewUserRealm(Admin))
	register(cur, app)
	attest(cur, app, 1, 10, 5, 4)
	testing.SetRealm(testing.NewCodeRealm(app))
	uassert.AbortsContains(t, cur, "cannot confirm", func() { Confirm(cross(cur), net, app, 10, hash) })
}

// Text a user wrote renders inert: no autolink, no strikethrough, no emphasis.
func TestUserTextRendersInert(cur realm, t *testing.T) {
	app := path("inert")
	testing.SetRealm(testing.NewUserRealm(Admin))
	register(cur, app)
	attest(cur, app, 1, 10, 5, 4)
	testing.SetRealm(testing.NewUserRealm(bob))
	Dispute(cross(cur), net, app, 10, "www.example.com ~~x~~ _y_")
	page := Render(net + ":" + app)
	uassert.False(t, strings.Contains(page, "~~x~~"))
	uassert.False(t, strings.Contains(page, " _y_"))
	uassert.False(t, strings.Contains(page, "www.example.com"))
	// the page offers the same calls as gnoweb action links
	uassert.True(t, strings.Contains(page, "$help&func=Dispute"))
	uassert.True(t, strings.Contains(page, "$help&func=Confirm"))
}

// IsEligible is what a paying realm asks: every refusal comes with a reason.
func TestIsEligible(cur realm, t *testing.T) {
	ok, why := IsEligible(net, path("elig-none"), 0, 0)
	uassert.False(t, ok)
	uassert.Equal(t, "not registered on onyx", why)

	app := path("elig")
	testing.SetRealm(testing.NewUserRealm(Admin))
	register(cur, app)
	ok, why = IsEligible(net, app, 0, 0)
	uassert.False(t, ok)
	uassert.Equal(t, "no snapshot yet", why)

	// organic MAU unknown until the team is declared
	Attest(cross(cur), net, app, 1, 10, "2026-12-15", 100, 40, 10, 30, NA, NA, NA, 300, 100,
		"Swap:100:40", "footfall/0.2.0 net=onyx", hash)
	_, why = IsEligible(net, app, 0, 0)
	uassert.Equal(t, "team not declared, so organic users are unknown", why)

	SetTeam(cross(cur), net, app, bob.String())
	attest(cur, app, 11, 20, 30, 25) // organic monthly active 24, retention 42.0%
	_, why = IsEligible(net, app, 20, 400)
	uassert.Equal(t, "no wallets root attached to the snapshot ending at block 20, so the counted wallets cannot be challenged", why)
	AttachRoot(cross(cur), net, app, 20, hash)
	ok, why = IsEligible(net, app, 20, 400)
	uassert.True(t, ok, why)
	uassert.Equal(t, "organic monthly active 24, snapshot ending at block 20", why)
	_, why = IsEligible(net, app, 30, 0)
	uassert.Equal(t, "organic monthly active 24 is below 30", why)
	_, why = IsEligible(net, app, 0, 500)
	uassert.Equal(t, "week-1 retention 42.0% is below 50.0%", why)
	uassert.Equal(t, "to=20 date=2026-12-15 organicMAU=24 organicUsers=29 retentionW1=420 openDisputes=0 blockingDisputes=0 confirmations=0 root=yes",
		OrganicSummary(net, app))

	// a dispute from any address is shown but does not block
	testing.SetRealm(testing.NewUserRealm(alice))
	Dispute(cross(cur), net, app, 20, "recount differs")
	ok, _ = IsEligible(net, app, 0, 0)
	uassert.True(t, ok)
	// one from an attestor blocks it until the admin dismisses it in public
	testing.SetRealm(testing.NewUserRealm(Admin))
	Dispute(cross(cur), net, app, 20, "verify gives another hash")
	ok, why = IsEligible(net, app, 0, 0)
	uassert.False(t, ok)
	uassert.Equal(t, "the snapshot ending at block 20 has 1 open dispute(s) from an attestor or proven on-chain", why)
	DismissDispute(cross(cur), net, app, 20, 1, "recount used another range")
	ok, _ = IsEligible(net, app, 0, 0)
	uassert.True(t, ok)

	// hidden realms never qualify
	Hide(cross(cur), net, app, "spam")
	_, why = IsEligible(net, app, 0, 0)
	uassert.Equal(t, "hidden from the leaderboard: spam", why)
}
