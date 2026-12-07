package tipjar

import (
	"chain"
	"strings"
	"testing"
)

const v2Path = "gno.land/r/g1r0wh7t0pzgge2j5g0j6plenq9y7xwdr240x4mz/tipjar/v2"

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

func TestTipJarV1Lifecycle(cur realm, t *testing.T) {
	alice := chain.PackageAddress("test/alice")
	pkgAddr := chain.PackageAddress("gno.land/r/g1r0wh7t0pzgge2j5g0j6plenq9y7xwdr240x4mz/tipjar/v1")
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 10000000}})

	// Alice tips 3 GNOT, withdraws 1.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{"ugnot", 3000000}})
	Deposit(cross(cur))
	if BalanceOf(alice) != 3000000 {
		t.Fatalf("balance after deposit: %d", BalanceOf(alice))
	}
	Withdraw(cross(cur), 1000000)
	if BalanceOf(alice) != 2000000 {
		t.Fatalf("balance after withdraw: %d", BalanceOf(alice))
	}

	// Only the admin can deprecate.
	expectAbort(t, "relay: only the admin can deprecate", func() { Deprecate(cross(cur), v2Path, "") })
	testing.SetRealm(testing.NewUserRealm(admin))
	Deprecate(cross(cur), v2Path, "v2 adds a leaderboard")

	// New deposits are closed; the page shows the banner.
	testing.SetRealm(testing.NewUserRealm(alice))
	expectAbort(t, "relay: this version is deprecated, use "+v2Path, func() { Deposit(cross(cur)) })
	if !strings.Contains(Render(""), "This version is deprecated") {
		t.Errorf("render has no banner:\n%s", Render(""))
	}

	// A random realm cannot pull Alice's funds.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/evil"))
	expectAbort(t, "relay: caller gno.land/r/test/evil is not the successor", func() {
		ReleaseForMigration(cross(cur), alice)
	})

	// The real successor can, exactly once.
	testing.SetRealm(testing.NewCodeRealm(v2Path))
	if got := ReleaseForMigration(cross(cur), alice); got != 2000000 {
		t.Fatalf("released %d, want 2000000", got)
	}
	if BalanceOf(alice) != 0 {
		t.Errorf("alice should have 0 left in v1")
	}
	expectAbort(t, "tipjar: nothing to migrate for "+alice.String(), func() {
		ReleaseForMigration(cross(cur), alice)
	})
}

func TestGnotFormat(t *testing.T) {
	cases := map[int64]string{0: "0 GNOT", 1500000: "1.5 GNOT", 2000000: "2 GNOT", 1: "0.000001 GNOT"}
	for in, want := range cases {
		if got := gnot(in); got != want {
			t.Errorf("gnot(%d) = %q, want %q", in, got, want)
		}
	}
}
