package tipjar

import (
	"chain"
	"strings"
	"testing"

	tipjarv1 "gno.land/r/g1r0wh7t0pzgge2j5g0j6plenq9y7xwdr240x4mz/tipjar/v1"
)

const selfPath = "gno.land/r/g1r0wh7t0pzgge2j5g0j6plenq9y7xwdr240x4mz/tipjar/v2"

func abortMsg(fn func()) string {
	r := revive(fn)
	if r == nil {
		return ""
	}
	switch v := r.(type) {
	case string:
		return v
	case error:
		return v.Error()
	}
	return "non-string panic"
}

func expectAbort(t *testing.T, want string, fn func()) {
	t.Helper()
	if got := abortMsg(fn); got != want {
		t.Errorf("want panic %q, got %q", want, got)
	}
}

func TestMigrateFromV1(cur realm, t *testing.T) {
	alice := chain.PackageAddress("test/alice")
	bob := chain.PackageAddress("test/bob")
	testing.IssueCoins(chain.PackageAddress(predecessor), chain.Coins{{"ugnot", 10000000}})

	// Alice tips 2 GNOT into v1.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{"ugnot", 2000000}})
	tipjarv1.Deposit(cross(cur))

	// Before v1 is deprecated, migration is refused by v1.
	expectAbort(t, "relay: caller "+selfPath+" is not the successor", func() { MigrateFrom(cross(cur)) })

	// Admin deprecates v1 in favour of v2.
	testing.SetRealm(testing.NewUserRealm(admin))
	tipjarv1.Deprecate(cross(cur), selfPath, "v2 adds a leaderboard")

	// Alice moves her balance with one call.
	testing.SetRealm(testing.NewUserRealm(alice))
	if got := MigrateFrom(cross(cur)); got != 2000000 {
		t.Fatalf("migrated %d, want 2000000", got)
	}
	if BalanceOf(alice) != 2000000 || tipjarv1.BalanceOf(alice) != 0 {
		t.Fatalf("after migrate: v2=%d v1=%d", BalanceOf(alice), tipjarv1.BalanceOf(alice))
	}
	expectAbort(t, "tipjar: nothing to migrate for "+alice.String(), func() { MigrateFrom(cross(cur)) })

	// Bob never used v1: nothing to migrate, but he can tip in v2.
	testing.SetRealm(testing.NewUserRealm(bob))
	expectAbort(t, "tipjar: nothing to migrate for "+bob.String(), func() { MigrateFrom(cross(cur)) })
	testing.SetOriginSend(chain.Coins{{"ugnot", 5000000}})
	Deposit(cross(cur))

	page := Render("")
	if !strings.Contains(page, "1 users brought 2 GNOT across") || !strings.Contains(page, "moved from v1") {
		t.Errorf("render missing migration info:\n%s", page)
	}
	// Bob (5 GNOT) ranks above Alice (2 GNOT).
	if strings.Index(page, "| 1 | "+short(bob)) < 0 {
		t.Errorf("bob should be #1:\n%s", page)
	}
}
