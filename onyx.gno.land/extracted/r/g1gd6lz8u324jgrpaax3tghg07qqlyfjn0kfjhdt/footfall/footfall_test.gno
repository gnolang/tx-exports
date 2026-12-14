package footfall

import (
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

const app = "gno.land/r/demo/app"

func attest(cur realm, from, to int64, users, mau int64) {
	Attest(cross(cur), app, from, to, "2026-12-15",
		1000, users, mau/2, mau, users-1, 900, 420, 120, "Swap:30,Deposit:12", "footfall/0.1.0 net=onyx")
}

func TestRegister(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	Register(cross(cur), app)
	uassert.True(t, IsRegistered(app))
	uassert.Equal(t, 1, Count())

	uassert.AbortsWithMessage(t, cur, "already registered: "+app, func() { Register(cross(cur), app) })
	uassert.AbortsWithMessage(t, cur, "path must start with gno.land/r/", func() { Register(cross(cur), "gno.land/p/demo/x") })
	uassert.AbortsWithMessage(t, cur, "path must include a namespace and a name", func() { Register(cross(cur), "gno.land/r/x") })
	uassert.AbortsWithMessage(t, cur, "invalid characters in path", func() { Register(cross(cur), "gno.land/r/a/b|c") })
}

func TestAttestPermissions(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "not an attestor", func() { attest(cur, 1, 100, 40, 20) })

	// the admin can always attest
	testing.SetRealm(testing.NewUserRealm(Admin))
	attest(cur, 1, 100, 40, 20)
	s, ok := Latest(app)
	uassert.True(t, ok)
	uassert.Equal(t, int64(40), s.Users)
	uassert.Equal(t, Admin, s.Attestor)

	// the admin adds bot as attestor, bot can then attest
	SetAttestor(cross(cur), bot, true)
	uassert.True(t, IsAttestor(bot))
	testing.SetRealm(testing.NewUserRealm(bot))
	attest(cur, 101, 200, 55, 30)
	s, _ = Latest(app)
	uassert.Equal(t, int64(55), s.Users)
	uassert.Equal(t, bot, s.Attestor)

	// only the admin manages attestors
	uassert.AbortsContains(t, cur, "caller is not owner", func() { SetAttestor(cross(cur), bob, true) })

	testing.SetRealm(testing.NewUserRealm(Admin))
	SetAttestor(cross(cur), bot, false)
	uassert.False(t, IsAttestor(bot))
}

func TestAttestValidation(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(Admin))
	uassert.AbortsWithMessage(t, cur, "not registered: gno.land/r/demo/none", func() {
		Attest(cross(cur), "gno.land/r/demo/none", 1, 2, "2026-12-15", 1, 1, 1, 1, 1, 0, 0, 0, "", "")
	})
	uassert.AbortsWithMessage(t, cur, "snapshot must end after the previous one", func() {
		Attest(cross(cur), app, 1, 150, "2026-12-15", 10, 5, 1, 1, 1, 0, 0, 0, "", "")
	})
	uassert.AbortsWithMessage(t, cur, "inconsistent counts", func() {
		Attest(cross(cur), app, 201, 300, "2026-12-15", 10, 50, 1, 1, 1, 0, 0, 0, "", "")
	})
	uassert.AbortsWithMessage(t, cur, "ratios are permille, 0 to 1000", func() {
		Attest(cross(cur), app, 201, 300, "2026-12-15", 10, 5, 1, 1, 1, 1001, 0, 0, "", "")
	})
	uassert.AbortsWithMessage(t, cur, "date must be YYYY-MM-DD", func() {
		Attest(cross(cur), app, 201, 300, "15/12", 10, 5, 1, 1, 1, 0, 0, 0, "", "")
	})
}

func TestHistoryAndCap(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(Admin))
	from := int64(1000)
	for i := 0; i < MaxSnapshots+5; i++ {
		attest(cur, from, from+10, int64(10+i), 8)
		from += 11
	}
	h := History(app, 1000)
	uassert.Equal(t, MaxSnapshots, len(h))
	uassert.Equal(t, int64(10+MaxSnapshots+4), h[len(h)-1].Users)
	uassert.Equal(t, 3, len(History(app, 3)))
}

func TestRenderAndBadge(cur realm, t *testing.T) {
	home := Render("")
	uassert.True(t, strings.Contains(home, "# Footfall"))
	uassert.True(t, strings.Contains(home, "/r/demo/app"))

	page := Render(app)
	uassert.True(t, strings.Contains(page, "## Latest (2026-12-15)"))
	uassert.True(t, strings.Contains(page, "| Organic share of calls | 90.0% |"))
	uassert.True(t, strings.Contains(page, "`Swap` | 30"))

	uassert.True(t, strings.Contains(Render("gno.land/r/x/unknown"), "is not registered"))
	uassert.True(t, strings.HasPrefix(Badge(app), "Footfall: **"))
	uassert.Equal(t, "Footfall: no data yet", Badge("gno.land/r/x/unknown"))
}

func TestFormat(t *testing.T) {
	uassert.Equal(t, "1,234,567", fmtInt(1234567))
	uassert.Equal(t, "999", fmtInt(999))
	uassert.Equal(t, "0", fmtInt(0))
	uassert.Equal(t, "42.5%", fmtPermille(425))
	uassert.Equal(t, "100.0%", fmtPermille(1000))
	uassert.Equal(t, "0.7%", fmtPermille(7))
}

func TestWarnings(t *testing.T) {
	uassert.Equal(t, "", warnings(Snapshot{Calls: 100, Users: 50, OrganicShare: 900, Top1Share: 100}))
	w := warnings(Snapshot{Calls: 100000, Users: 3, OrganicShare: 100, Top1Share: 800})
	uassert.True(t, strings.Contains(w, "One wallet makes 80.0%"))
	uassert.True(t, strings.Contains(w, "team or wallets it funded"))
	uassert.True(t, strings.Contains(w, "automated traffic"))
}
