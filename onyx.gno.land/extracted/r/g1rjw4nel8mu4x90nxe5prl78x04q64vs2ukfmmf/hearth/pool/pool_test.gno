package pool

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"

	"gno.land/r/g1rjw4nel8mu4x90nxe5prl78x04q64vs2ukfmmf/hearth/hlum"
	"gno.land/r/g1rjw4nel8mu4x90nxe5prl78x04q64vs2ukfmmf/hearth/husd"
	"gno.land/r/g1rjw4nel8mu4x90nxe5prl78x04q64vs2ukfmmf/hearth/oracle"
)

const (
	husdKey = "gno.land/r/g1rjw4nel8mu4x90nxe5prl78x04q64vs2ukfmmf/hearth/husd.HUSD"
	hlumKey = "gno.land/r/g1rjw4nel8mu4x90nxe5prl78x04q64vs2ukfmmf/hearth/hlum.HLUM"
	admin   = address("g1rjw4nel8mu4x90nxe5prl78x04q64vs2ukfmmf")
)

var (
	alice = testutils.TestAddress("alice") // supplies HUSD
	bob   = testutils.TestAddress("bob")   // supplies HLUM, borrows HUSD
	carol = testutils.TestAddress("carol") // liquidator
	dave  = testutils.TestAddress("dave")
)

func TestMarketsListed(cur realm, t *testing.T) {
	uassert.Equal(t, 3, len(markets))
	uassert.Equal(t, "GNOT", markets[0].Symbol)
	uassert.Equal(t, "HUSD", markets[1].Symbol)
	uassert.Equal(t, "HLUM", markets[2].Symbol)
	uassert.True(t, strings.Contains(MarketsJSON(), `"symbol":"HLUM"`))
}

func TestLifecycle(cur realm, t *testing.T) {
	// prices: GNOT $2, HUSD $1, HLUM $4
	testing.SetRealm(testing.NewUserRealm(admin))
	oracle.SetPrices(cross(cur), "ugnot=200000000,"+husdKey+"=100000000,"+hlumKey+"=400000000")
	pool := PoolAddress()

	// Alice supplies 1,000 HUSD.
	testing.SetRealm(testing.NewUserRealm(alice))
	husd.Faucet(cross(cur))
	husd.Approve(cross(cur), pool, 1_000_000_000)
	Supply(cross(cur), husdKey, 1_000_000_000)
	uassert.Equal(t, int64(1_000_000_000), husd.BalanceOf(pool))

	// Bob supplies 100 HLUM ($400) and borrows 200 HUSD (limit 55% = $220).
	testing.SetRealm(testing.NewUserRealm(bob))
	hlum.Faucet(cross(cur))
	hlum.Approve(cross(cur), pool, 100_000_000)
	Supply(cross(cur), hlumKey, 100_000_000)
	Borrow(cross(cur), husdKey, 200_000_000)
	uassert.Equal(t, int64(200_000_000), husd.BalanceOf(bob))

	// Borrowing past the limit fails.
	uassert.AbortsContains(t, cur, "insufficient collateral", func() {
		Borrow(cross(cur), husdKey, 30_000_000)
	})
	// Withdrawing all collateral fails while in debt.
	uassert.AbortsContains(t, cur, "insufficient collateral", func() {
		Withdraw(cross(cur), hlumKey, 100_000_000)
	})

	// Time passes, interest accrues: debt grows above principal.
	testing.SkipHeights(1_000_000) // ~58 days at 5s blocks
	testing.SetRealm(testing.NewUserRealm(admin))
	oracle.SetPrices(cross(cur), "ugnot=200000000,"+husdKey+"=100000000,"+hlumKey+"=400000000")
	a := getAccount(bob)
	ms := snapshot()
	debt := a.debt(ms[1])
	uassert.True(t, debt > 200_000_000, "debt should have grown")
	// Alice earns: her supply is worth more than she put in.
	uassert.True(t, getAccount(alice).supplied(ms[1]) > 1_000_000_000, "supplier should earn interest")

	// Price of HLUM crashes to $2.50: bob's HF = 100*2.5*0.65/~201 < 1.
	testing.SetRealm(testing.NewUserRealm(admin))
	oracle.SetPrices(cross(cur), hlumKey+"=250000000")
	h := getAccount(bob).health(snapshot(), viewPrice)
	uassert.True(t, h.Factor() < 10_000, "bob should be liquidatable")
	uassert.True(t, strings.Contains(AtRiskJSON(5), bob.String()))

	// Carol liquidates half of bob's HUSD debt and receives HLUM + 10% bonus.
	testing.SetRealm(testing.NewUserRealm(carol))
	husd.Faucet(cross(cur))
	husd.Approve(cross(cur), pool, 1_000_000_000)
	before := getAccount(bob).Supply[2]
	Liquidate(cross(cur), bob, husdKey, hlumKey, 1_000_000_000)
	after := getAccount(bob).Supply[2]
	uassert.True(t, after < before, "collateral seized")
	seized := getAccount(carol).supplied(snapshot()[2])
	// repaid ~= 50% of ~201 HUSD = ~100.6 => seize ~= 100.6*1.1/2.5 ~= 44.3 HLUM
	uassert.True(t, seized > 43_000_000 && seized < 46_000_000, "seized amount within bounds")

	// Carol can't liquidate a healthy account.
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsContains(t, cur, "unknown borrower", func() {
		Liquidate(cross(cur), dave, husdKey, hlumKey, 1)
	})

	// Bob repays the rest of his debt in full and withdraws remaining collateral.
	testing.SetRealm(testing.NewUserRealm(bob))
	husd.Faucet(cross(cur)) // more than enough after the 1h cooldown? first drip for bob
	husd.Approve(cross(cur), pool, 1_000_000_000)
	Repay(cross(cur), husdKey, 0)
	uassert.Equal(t, int64(0), getAccount(bob).debt(snapshot()[1]))
	Withdraw(cross(cur), hlumKey, 0)
	uassert.Equal(t, int64(0), getAccount(bob).Supply[2])

	// Alice withdraws everything including interest.
	testing.SetRealm(testing.NewUserRealm(alice))
	Withdraw(cross(cur), husdKey, 0)
	uassert.True(t, husd.BalanceOf(alice) > 1_000_000_000, "alice withdrew principal + interest")

	uassert.True(t, strings.Contains(Render(""), "Markets"))
	uassert.True(t, strings.Contains(Render("account/"+bob.String()), "Health factor"))
}

func TestAdminOnly(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "not owner", func() {
		SetPaused(cross(cur), husdKey, true)
	})
	testing.SetRealm(testing.NewUserRealm(admin))
	SetPaused(cross(cur), husdKey, true)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "paused", func() {
		Borrow(cross(cur), husdKey, 1)
	})
	testing.SetRealm(testing.NewUserRealm(admin))
	SetPaused(cross(cur), husdKey, false)
	uassert.AbortsContains(t, cur, "liquidation threshold", func() {
		SetRiskParams(cross(cur), hlumKey, 9_000, 9_500, 1_000, 1_000)
	})
}
