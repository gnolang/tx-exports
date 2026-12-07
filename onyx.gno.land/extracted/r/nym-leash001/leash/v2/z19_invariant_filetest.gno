// PKGPATH: gno.land/r/nym-leash001/test

package test

import (
	"chain"
	"chain/banker"
	"testing"

	"gno.land/p/nt/testutils/v0"
	leash "gno.land/r/nym-leash001/leash/v2"
	"gno.land/r/nym-leash001/lshusd"
)

func main(cur realm) {
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	vault := chain.PackageAddress("gno.land/r/nym-leash001/leash/v2")
	bank := banker.NewReadonlyBanker()

	testing.IssueCoins(vault, chain.Coins{{"ugnot", 700}})
	testing.SetOriginSend(chain.Coins{{"ugnot", 700}})
	testing.SetRealm(testing.NewUserRealm(alice))
	leash.Deposit(cross(cur))
	lshusd.Faucet(cross(cur))
	lshusd.Approve(cross(cur), vault, 500)
	leash.DepositToken(cross(cur), lshusd.Key, 500)

	testing.IssueCoins(vault, chain.Coins{{"ugnot", 300}})
	testing.SetOriginSend(chain.Coins{{"ugnot", 300}})
	testing.SetRealm(testing.NewUserRealm(bob))
	leash.Deposit(cross(cur))
	lshusd.Faucet(cross(cur))
	lshusd.Approve(cross(cur), vault, 900)
	leash.DepositToken(cross(cur), lshusd.Key, 900)
	leash.Withdraw(cross(cur), 120)
	leash.WithdrawToken(cross(cur), lshusd.Key, 333)

	testing.SetRealm(testing.NewUserRealm(alice))
	leash.Withdraw(cross(cur), 700)
	leash.WithdrawToken(cross(cur), lshusd.Key, 1)

	gnotSum := leash.GetBalance(alice, "ugnot") + leash.GetBalance(bob, "ugnot")
	tokSum := leash.GetBalance(alice, lshusd.Key) + leash.GetBalance(bob, lshusd.Key)
	println("ugnot", gnotSum, bank.GetCoins(vault).AmountOf("ugnot"))
	println("lshUSD", tokSum, lshusd.BalanceOf(vault))
}

// Output:
// ugnot 180 180
// lshUSD 1066 1066
