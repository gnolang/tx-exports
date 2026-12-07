package lshusd

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func TestKey(t *testing.T) {
	uassert.Equal(t, "gno.land/r/nym-leash001/lshusd.lshUSD", Key)
}

func TestFaucetOncePerDay(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))

	Faucet(cross(cur))
	uassert.Equal(t, FaucetAmount, BalanceOf(alice))
	uassert.Equal(t, FaucetAmount, TotalSupply())

	uassert.AbortsContains(t, cur, "faucet already claimed", func(cur realm) { Faucet(cur) })
	uassert.Equal(t, FaucetAmount, BalanceOf(alice))

	testing.SkipHeights(faucetCooldown/5 + 1)
	Faucet(cross(cur))
	uassert.Equal(t, 2*FaucetAmount, BalanceOf(alice))
}

func TestFaucetPerAddress(cur realm, t *testing.T) {
	bob := testutils.TestAddress("bob")
	testing.SetRealm(testing.NewUserRealm(bob))

	Faucet(cross(cur))
	uassert.Equal(t, FaucetAmount, BalanceOf(bob))
}
