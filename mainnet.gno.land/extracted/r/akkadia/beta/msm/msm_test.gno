package msm_test

import (
	"chain"
	"math"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/akkadia/beta/admin"
	"gno.land/r/akkadia/beta/msm"
)

func TestMoonsilverPayments(cur realm, t *testing.T) {
	owner := testutils.TestAddress("msmOwner")
	operator := testutils.TestAddress("msmOperator")
	shop := testing.NewCodeRealm("gno.land/r/example/shop")

	uassert.Equal(t, "Moonsilver Mark", msm.GetName())
	uassert.Equal(t, "msm", msm.GetSymbol())
	uassert.Equal(t, 6, msm.GetDecimals())
	uassert.Equal(t, int64(0), msm.TotalSupply())
	uassert.False(t, msm.IsFrozen())

	authority := testutils.TestAddress("msmAdmin")
	testing.SetOriginCaller(admin.GetAdmin())
	testing.SetRealm(testing.NewUserRealm(admin.GetAdmin()))
	admin.TransferAdmin(cross(cur), authority)
	testing.SetOriginCaller(authority)
	testing.SetRealm(testing.NewUserRealm(authority))
	admin.AcceptAdmin(cross(cur))
	admin.SetOperator(cross(cur), operator)
	// Amounts below are raw units, including transfers of 0.000001 MSM.
	msm.Mint(cross(cur), owner, 1)

	// A relay does not inherit the admin signer's mint authority.
	testing.SetRealm(shop)
	assertAbort(t, cur, "admin or operator access required", func(_ int, rlm realm) {
		msm.Mint(cross(rlm), owner, 1)
	})
	testing.SetOriginCaller(operator)
	testing.SetRealm(testing.NewUserRealm(operator))
	msm.Mint(cross(cur), owner, 9)
	assertAbort(t, cur, "msm amount must be positive", func(_ int, rlm realm) {
		msm.Mint(cross(rlm), owner, 0)
	})
	assertAbort(t, cur, "msm mint failed: mint overflow", func(_ int, rlm realm) {
		msm.Mint(cross(rlm), owner, math.MaxInt64)
	})

	assertAbort(t, cur, "admin access required", func(_ int, rlm realm) {
		msm.SetFrozen(cross(rlm), true)
	})

	testing.SetOriginCaller(owner)
	testing.SetRealm(testing.NewUserRealm(owner))
	assertAbort(t, cur, "admin or operator access required", func(_ int, rlm realm) {
		msm.Mint(cross(rlm), owner, 1)
	})
	testing.SetOriginSend(chain.Coins{{"ugnot", 1}})
	assertAbort(t, cur, "attached coins not allowed", func(_ int, rlm realm) {
		msm.Transfer(cross(rlm), operator, 1)
	})
	testing.SetOriginSend(chain.Coins{})
	msm.Transfer(cross(cur), operator, 1)
	msm.Approve(cross(cur), shop.Address(), 6)
	testing.SetRealm(shop)
	msm.TransferFrom(cross(cur), owner, shop.Address(), 1)

	testing.SetOriginCaller(authority)
	testing.SetRealm(testing.NewUserRealm(authority))
	msm.SetFrozen(cross(cur), true)
	testing.SetOriginCaller(owner)
	testing.SetRealm(testing.NewUserRealm(owner))
	assertAbort(t, cur, "msm is frozen", func(_ int, rlm realm) {
		msm.Transfer(cross(rlm), operator, 1)
	})
	assertAbort(t, cur, "msm is frozen", func(_ int, rlm realm) {
		msm.Approve(cross(rlm), shop.Address(), 0)
	})
	testing.SetRealm(shop)
	assertAbort(t, cur, "msm is frozen", func(_ int, rlm realm) {
		msm.TransferFrom(cross(rlm), owner, shop.Address(), 1)
	})
	uassert.Equal(t, int64(5), msm.Allowance(owner, shop.Address()))
	testing.SetOriginCaller(authority)
	testing.SetRealm(testing.NewUserRealm(authority))
	msm.SetFrozen(cross(cur), false)
	testing.SetOriginCaller(owner)
	testing.SetRealm(shop)
	assertAbort(t, cur, "msm transfer failed: insufficient allowance", func(_ int, rlm realm) {
		msm.TransferFrom(cross(rlm), owner, shop.Address(), 6)
	})
	msm.TransferFrom(cross(cur), owner, shop.Address(), 4)
	uassert.Equal(t, int64(1), msm.Allowance(owner, shop.Address()))
	uassert.Equal(t, int64(4), msm.BalanceOf(owner))
	uassert.Equal(t, int64(5), msm.BalanceOf(shop.Address()))
	uassert.Equal(t, int64(1), msm.BalanceOf(operator))
	uassert.Equal(t, int64(10), msm.TotalSupply())
	uassert.Equal(t, "4", msm.Render("balance/"+owner.String()))
	uassert.Equal(t, "404", msm.Render("balance/invalid"))
	for _, text := range []string{"Moonsilver Mark", "$msm", "**Decimals**: 6", "**Total supply**: 10", "**Frozen**: false"} {
		uassert.True(t, strings.Contains(msm.Render(""), text))
	}
}

func assertAbort(t *testing.T, rlm realm, message string, call func(int, realm)) {
	t.Helper()
	uassert.AbortsWithMessage(t, rlm, message, func() { call(0, rlm) })
}
