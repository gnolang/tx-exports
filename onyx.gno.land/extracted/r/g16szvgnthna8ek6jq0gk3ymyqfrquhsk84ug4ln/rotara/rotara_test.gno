package rotara

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/ufmt/v0"
)

const realmPath = "gno.land/r/g16szvgnthna8ek6jq0gk3ymyqfrquhsk84ug4ln/rotara"

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
	eve   = testutils.TestAddress("eve")
)

func balance(a address) int64 {
	b := banker.NewReadonlyBanker()
	return b.GetCoin(a, denom)
}

// send simulates coins attached to the next wallet call.
// (Unit tests don't move the coins, so we credit the realm ourselves.)
// Call testing.SetRealm in the test body itself: it only affects that frame.
func send(amt int64) {
	if amt > 0 {
		testing.IssueCoins(chain.PackageAddress(realmPath), chain.Coins{{denom, amt}})
		testing.SetOriginSend(chain.Coins{{denom, amt}})
	} else {
		testing.SetOriginSend(nil)
	}
}

// mustPanic checks that f aborts with a message containing want.
func mustPanic(t *testing.T, want string, f func()) {
	t.Helper()
	r := revive(f)
	if r == nil {
		t.Fatalf("expected %q, but nothing went wrong", want)
	}
	msg := ufmt.Sprintf("%v", r)
	if !strings.Contains(msg, want) {
		t.Fatalf("got %q, want it to contain %q", msg, want)
	}
}

func setup(cur realm) int {
	testing.SetRealm(testing.NewUserRealm(alice)); send(0)
	id := CreateCircle(cross(cur), "Friends", 1000000, 3)
	testing.SetRealm(testing.NewUserRealm(bob)); send(0)
	Join(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(carol)); send(0)
	Join(cross(cur), id)
	return id
}

func TestFullCircle(cur realm, t *testing.T) {
	circles = nil
	id := setup(cur)
	people := []address{alice, bob, carol}
	for round, winner := range people {
		before := balance(winner)
		for i, p := range people {
			testing.SetRealm(testing.NewUserRealm(p)); send(1000000)
			Pay(cross(cur), id)
			if i < 2 && balance(winner) != before {
				t.Fatalf("round %d: pot paid too early", round)
			}
		}
		if got := balance(winner) - before; got != 3000000 {
			t.Fatalf("round %d: winner got %d, want 3000000", round, got)
		}
		if got := balance(chain.PackageAddress(realmPath)); got != 0 {
			t.Fatalf("round %d: realm kept %d", round, got)
		}
	}
	if !strings.Contains(Render("0"), "finished") {
		t.Errorf("circle should show finished")
	}
}

func TestRefusals(cur realm, t *testing.T) {
	circles = nil
	id := setup(cur)

	testing.SetRealm(testing.NewUserRealm(eve)); send(1000000)
	mustPanic(t, "not in this circle", func() { Pay(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(alice)); send(500000)
	mustPanic(t, "wrong amount", func() { Pay(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(alice)); send(0)
	mustPanic(t, "exactly one share", func() { Pay(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{"uatom", 1000000}})
	mustPanic(t, "exactly one share", func() { Pay(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(alice)); send(1000000)
	Pay(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(alice)); send(1000000)
	mustPanic(t, "already paid", func() { Pay(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(eve)); send(0)
	mustPanic(t, "circle is full", func() { Join(cross(cur), id) })
	mustPanic(t, "circle not found", func() { Join(cross(cur), 9) })
}

func TestRender(cur realm, t *testing.T) {
	circles = nil
	id := setup(cur)
	testing.SetRealm(testing.NewUserRealm(alice)); send(1000000)
	Pay(cross(cur), id)
	page := Render("0")
	for _, want := range []string{"Friends", "Pot:** 3 GNOT", "1 of 3 paid", "Whose turn", "Round 1 of 3", "✅", "👑"} {
		if !strings.Contains(page, want) {
			t.Errorf("page missing %q:\n%s", want, page)
		}
	}
	if !strings.Contains(Render(""), "Friends") {
		t.Errorf("list missing circle")
	}
}

func TestData(cur realm, t *testing.T) {
	circles = nil
	id := setup(cur)
	testing.SetRealm(testing.NewUserRealm(alice)); send(1000000)
	Pay(cross(cur), id)
	one := Render("data/0")
	for _, want := range []string{`"name":"Friends"`, `"amount":1000000`, `"paidCount":1`, `"full":true`, `"paid":true`} {
		if !strings.Contains(one, want) {
			t.Errorf("data missing %q: %s", want, one)
		}
	}
	if !strings.HasPrefix(Render("data"), "[{") || Render("data/7") != "null" {
		t.Errorf("bad list/null data")
	}
}
