package ale_token

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func TestTokenMeta(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice0")
	owner = alice
	mintInitial(alice) // same code path init uses on chain
	uassert.Equal(t, "Ale", Name())
	uassert.Equal(t, "ALE", Symbol())
	uassert.Equal(t, 6, Decimals())
	uassert.Equal(t, initialSupply, TotalSupply())
	uassert.Equal(t, maxSupply, MaxSupply())
	uassert.Equal(t, initialSupply, TotalMinted())
	uassert.Equal(t, alice, Owner())
	uassert.Equal(t, "gno.land/r/g1wxpdsh7kt77eg4pm4wc2jx9lm5q5afnx6y053r/ale_token.ALE", TokenKey)
}

func TestTransfer(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	checkErr(privateLedger.Mint(alice, 10_000_000))

	testing.SetRealm(testing.NewUserRealm(alice))
	Transfer(cross(cur), bob, 4_000_000)
	uassert.Equal(t, int64(6_000_000), BalanceOf(alice))
	uassert.Equal(t, int64(4_000_000), BalanceOf(bob))

	// Overspend panics.
	uassert.AbortsWithMessage(t, cur, "insufficient balance", func() {
		Transfer(cross(cur), bob, 7_000_000)
	})
}

func TestApproveTransferFrom(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice2")
	bob := testutils.TestAddress("bob2")
	carl := testutils.TestAddress("carl2")
	checkErr(privateLedger.Mint(alice, 10_000_000))

	testing.SetRealm(testing.NewUserRealm(alice))
	Approve(cross(cur), carl, 3_000_000)
	uassert.Equal(t, int64(3_000_000), Allowance(alice, carl))

	// Carl spends Alice's allowance to pay Bob.
	testing.SetRealm(testing.NewUserRealm(carl))
	TransferFrom(cross(cur), alice, bob, 3_000_000)
	uassert.Equal(t, int64(7_000_000), BalanceOf(alice))
	uassert.Equal(t, int64(3_000_000), BalanceOf(bob))
	uassert.Equal(t, int64(0), Allowance(alice, carl))

	// No allowance left: further TransferFrom panics.
	uassert.AbortsWithMessage(t, cur, "insufficient allowance", func() {
		TransferFrom(cross(cur), alice, bob, 1)
	})
}

func TestFaucetCooldown(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice3")
	bob := testutils.TestAddress("bob3")

	testing.SetRealm(testing.NewUserRealm(alice))
	Faucet(cross(cur))
	uassert.Equal(t, faucetAmount, BalanceOf(alice))

	// Same address, same height: cooldown panics.
	uassert.AbortsWithMessage(t, cur, "faucet cooldown: wait 100 blocks between claims", func() {
		Faucet(cross(cur))
	})

	// A different address can claim right away.
	testing.SetRealm(testing.NewUserRealm(bob))
	Faucet(cross(cur))
	uassert.Equal(t, faucetAmount, BalanceOf(bob))

	// After 100 blocks Alice can claim again.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SkipHeights(100)
	Faucet(cross(cur))
	uassert.Equal(t, 2*faucetAmount, BalanceOf(alice))
}

func TestMintCap(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice4")
	bob := testutils.TestAddress("bob4")
	owner = alice

	// Non-owner cannot mint.
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "only the owner can mint", func() {
		Mint(cross(cur), bob, 1)
	})

	// Owner cannot mint past the cap.
	testing.SetRealm(testing.NewUserRealm(alice))
	room := maxSupply - totalMinted
	supplyBefore := TotalSupply()
	uassert.AbortsWithMessage(t, cur, "mint would exceed the max supply", func() {
		Mint(cross(cur), bob, room+1)
	})
	Mint(cross(cur), bob, room)
	uassert.Equal(t, supplyBefore+room, TotalSupply())
	uassert.Equal(t, maxSupply, TotalMinted())
}

func TestBurn(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice5")
	checkErr(privateLedger.Mint(alice, 5_000_000))
	before := TotalSupply()

	testing.SetRealm(testing.NewUserRealm(alice))
	Burn(cross(cur), 2_000_000)
	uassert.Equal(t, int64(3_000_000), BalanceOf(alice))
	uassert.Equal(t, before-2_000_000, TotalSupply())
}
