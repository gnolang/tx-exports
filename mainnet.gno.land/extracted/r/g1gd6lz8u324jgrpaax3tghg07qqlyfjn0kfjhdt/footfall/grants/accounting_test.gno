package grants

import (
	"chain"
	"testing"

	"gno.land/p/nt/uassert/v0"

	"gno.land/r/g1gd6lz8u324jgrpaax3tghg07qqlyfjn0kfjhdt/footfall/v5"
)

// Accounting invariants, checked after every operation:
//   - reserved is exactly the sum of every round's Budget;
//   - reserved never exceeds the realm's ugnot balance, so every promise
//     made to a round can be paid;
//   - no Budget is negative.

func sumBudgets() int64 {
	var sum int64
	rounds.Iterate("", "", func(_ string, v any) bool {
		sum += v.(*Round).Budget
		return false
	})
	return sum
}

// unreserved is free() seen from outside: the test's own realm is not this one.
func unreserved() int64 { return balance(here) - reserved }

func invariants(t *testing.T, step string) {
	t.Helper()
	if s := sumBudgets(); s != reserved {
		t.Fatalf("%s: reserved %d but rounds hold %d", step, reserved, s)
	}
	if b := balance(here); reserved > b {
		t.Fatalf("%s: reserved %d exceeds the balance %d", step, reserved, b)
	}
	rounds.Iterate("", "", func(_ string, v any) bool {
		if v.(*Round).Budget < 0 {
			t.Fatalf("%s: round %d has a negative budget", step, v.(*Round).ID)
		}
		return false
	})
}

// A whole season: two rounds funded, claims paid, a refused claim, a round
// closed, the rest withdrawn. The invariants hold after every step.
func TestReservesCoverPromisesAfterEveryStep(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(footfall.Admin))
	testing.IssueCoins(here, chain.Coins{{"ugnot", 10000 + reserved}})
	invariants(t, "start")
	a := OpenRound(cross(cur), "Season A", 20, 0, 300)
	b := OpenRound(cross(cur), "Season B", 25, 0, 400)
	invariants(t, "open")
	Fund(cross(cur), a, 600)
	invariants(t, "fund a")
	Fund(cross(cur), b, 400)
	invariants(t, "fund b")

	r1, r2, r3 := "gno.land/r/demo/acct1", "gno.land/r/demo/acct2", "gno.land/r/demo/acct3"
	measured(cur, r1, 20, 300)
	measured(cur, r2, 20, 300)
	measured(cur, r3, 30, 300)
	enter(cur, a, r1)
	enter(cur, a, r2)
	enter(cur, b, r3)
	enter(cur, b, r1)
	invariants(t, "enter")

	testing.SetRealm(testing.NewUserRealm(alice))
	Claim(cross(cur), a, net, r1)
	invariants(t, "claim a/r1")
	Claim(cross(cur), a, net, r2)
	invariants(t, "claim a/r2")
	uassert.Equal(t, int64(0), mustRound(a).Budget)
	Claim(cross(cur), b, net, r3)
	invariants(t, "claim b/r3")
	uassert.AbortsContains(t, cur, "20 is below 25", func() { Claim(cross(cur), b, net, r1) })
	invariants(t, "refused claim")

	testing.SetRealm(testing.NewUserRealm(footfall.Admin))
	CloseRound(cross(cur), b)
	invariants(t, "close b")
	Withdraw(cross(cur), unreserved())
	invariants(t, "withdraw all free")
	uassert.Equal(t, reserved, balance(here))
}

// Withdraw takes only what no round reserved: one ugnot more is refused,
// the exact free amount is allowed, and the reserve still pays the prize.
func TestWithdrawNeverTouchesAReserve(cur realm, t *testing.T) {
	id := round(cur) // 1000 sent, 500 reserved
	app := "gno.land/r/demo/acct-withdraw"
	measured(cur, app, 30, 300)
	enter(cur, id, app)
	testing.SetRealm(testing.NewUserRealm(footfall.Admin))
	f := unreserved()
	uassert.AbortsContains(t, cur, "reserved for a round", func() { Withdraw(cross(cur), f+1) })
	uassert.AbortsContains(t, cur, "must be positive", func() { Withdraw(cross(cur), 0) })
	Withdraw(cross(cur), f)
	invariants(t, "withdraw")
	uassert.Equal(t, int64(0), unreserved())

	before := balance(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	Claim(cross(cur), id, net, app)
	uassert.Equal(t, before+500, balance(alice))
	invariants(t, "claim after withdraw")
}

// Fund cannot promise money the realm does not hold, counting what other
// rounds already reserved.
func TestFundCannotPromiseMoreThanFree(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(footfall.Admin))
	testing.IssueCoins(here, chain.Coins{{"ugnot", 700 + reserved}})
	a := OpenRound(cross(cur), "Fund A", 0, 0, 100)
	b := OpenRound(cross(cur), "Fund B", 0, 0, 100)
	Fund(cross(cur), a, 500)
	uassert.AbortsContains(t, cur, "not enough unreserved GNOT", func() { Fund(cross(cur), b, 201) })
	Fund(cross(cur), b, 200)
	invariants(t, "fund to the last ugnot")
	uassert.Equal(t, int64(0), unreserved())
	uassert.AbortsContains(t, cur, "must be positive", func() { Fund(cross(cur), a, -5) })
	CloseRound(cross(cur), a)
	uassert.AbortsContains(t, cur, "round is closed", func() { Fund(cross(cur), a, 1) })
	uassert.Equal(t, int64(500), unreserved())
	CloseRound(cross(cur), b)
	invariants(t, "closed both")
}

// A round pays until its reserve runs out, then refuses with a reason, even
// when the realm still holds unreserved GNOT.
func TestReserveRunsOut(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(footfall.Admin))
	testing.IssueCoins(here, chain.Coins{{"ugnot", 5000 + reserved}})
	id := OpenRound(cross(cur), "Small pot", 20, 0, 300)
	Fund(cross(cur), id, 400) // one prize and change
	p1, p2 := "gno.land/r/demo/pot1", "gno.land/r/demo/pot2"
	measured(cur, p1, 30, 300)
	measured(cur, p2, 30, 300)
	enter(cur, id, p1)
	enter(cur, id, p2)
	testing.SetRealm(testing.NewUserRealm(alice))
	Claim(cross(cur), id, net, p1)
	uassert.AbortsContains(t, cur, "reserve is used up", func() { Claim(cross(cur), id, net, p2) })
	invariants(t, "used up")
	testing.SetRealm(testing.NewUserRealm(footfall.Admin))
	Fund(cross(cur), id, 300)
	testing.SetRealm(testing.NewUserRealm(alice))
	Claim(cross(cur), id, net, p2)
	invariants(t, "topped up and paid")
	uassert.Equal(t, int64(100), mustRound(id).Budget)
}

// A realm is paid once per round.
func TestPaidOncePerRound(cur realm, t *testing.T) {
	id := round(cur)
	app := "gno.land/r/demo/acct-once"
	measured(cur, app, 30, 300)
	enter(cur, id, app)
	testing.SetRealm(testing.NewUserRealm(alice))
	Claim(cross(cur), id, net, app)
	uassert.AbortsContains(t, cur, "already paid", func() { Claim(cross(cur), id, net, app) })
	ok, why := Check(id, net, app)
	uassert.False(t, ok)
	uassert.Equal(t, "already paid", why)
	testing.SetRealm(testing.NewUserRealm(footfall.Admin))
	uassert.AbortsContains(t, cur, "already entered", func() { Enter(cross(cur), id, net, app, bob) })
}

// Rounds and entries refuse bad input before any money moves.
func TestRoundAndEntryValidation(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(footfall.Admin))
	uassert.AbortsContains(t, cur, "no markdown", func() { OpenRound(cross(cur), "", 0, 0, 1) })
	uassert.AbortsContains(t, cur, "no markdown", func() { OpenRound(cross(cur), "[click](x)", 0, 0, 1) })
	uassert.AbortsContains(t, cur, "permille", func() { OpenRound(cross(cur), "r", 0, 1001, 1) })
	uassert.AbortsContains(t, cur, "permille", func() { OpenRound(cross(cur), "r", -1, 0, 1) })
	uassert.AbortsContains(t, cur, "prize must be positive", func() { OpenRound(cross(cur), "r", 0, 0, 0) })
	id := OpenRound(cross(cur), "Validation", 0, 0, 1)
	uassert.AbortsContains(t, cur, "not registered on Footfall", func() {
		Enter(cross(cur), id, net, "gno.land/r/demo/never-registered", alice)
	})
	uassert.AbortsContains(t, cur, "no round 99999", func() { Enter(cross(cur), 99999, net, "x", alice) })
	ok, why := Check(id, net, "gno.land/r/demo/never-entered")
	uassert.False(t, ok)
	uassert.Equal(t, "not entered in this round", why)
	CloseRound(cross(cur), id)
	uassert.AbortsContains(t, cur, "round is closed", func() { Enter(cross(cur), id, net, "x", alice) })
}
