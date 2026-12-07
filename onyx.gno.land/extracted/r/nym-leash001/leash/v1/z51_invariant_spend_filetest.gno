// PKGPATH: gno.land/r/nym-leash001/test

package test

import (
	"chain"
	"chain/banker"
	"testing"

	"gno.land/p/nt/testutils/v0"
	leash "gno.land/r/nym-leash001/leash/v1"
	"gno.land/r/nym-leash001/lshusd"
)

func main(cur realm) {
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	agentA := testutils.TestAddress("agentA")
	agentB := testutils.TestAddress("agentB")
	shop := testutils.TestAddress("shop")
	vault := chain.PackageAddress("gno.land/r/nym-leash001/leash/v1")
	bank := banker.NewReadonlyBanker()

	testing.IssueCoins(vault, chain.Coins{{"ugnot", 700}})
	testing.SetOriginSend(chain.Coins{{"ugnot", 700}})
	testing.SetRealm(testing.NewUserRealm(alice))
	leash.Deposit(cross(cur))
	lshusd.Faucet(cross(cur))
	lshusd.Approve(cross(cur), vault, 500)
	leash.DepositToken(cross(cur), lshusd.Key, 500)
	leash.SetAllowance(cross(cur), agentA, "ugnot", 1000, 3600, 0, 0, nil)
	leash.SetAllowance(cross(cur), agentA, lshusd.Key, 1000, 3600, 0, 0, nil)

	testing.IssueCoins(vault, chain.Coins{{"ugnot", 300}})
	testing.SetOriginSend(chain.Coins{{"ugnot", 300}})
	testing.SetRealm(testing.NewUserRealm(bob))
	leash.Deposit(cross(cur))
	lshusd.Faucet(cross(cur))
	lshusd.Approve(cross(cur), vault, 900)
	leash.DepositToken(cross(cur), lshusd.Key, 900)
	leash.SetAllowance(cross(cur), agentB, "ugnot", 1000, 3600, 0, 0, nil)
	leash.SetAllowance(cross(cur), agentB, lshusd.Key, 1000, 3600, 0, 0, nil)
	testing.SetOriginSend(nil)
	leash.Withdraw(cross(cur), 120)
	leash.WithdrawToken(cross(cur), lshusd.Key, 333)

	testing.SetRealm(testing.NewUserRealm(agentA))
	leash.Spend(cross(cur), "ugnot", shop, 250, "", 0)
	leash.Spend(cross(cur), lshusd.Key, shop, 77, "", 0)
	testing.SetRealm(testing.NewUserRealm(agentB))
	leash.Spend(cross(cur), "ugnot", shop, 80, "", 0)
	leash.Spend(cross(cur), lshusd.Key, shop, 400, "", 0)

	testing.SetRealm(testing.NewUserRealm(alice))
	leash.Withdraw(cross(cur), 300)
	leash.WithdrawToken(cross(cur), lshusd.Key, 1)

	gnotSum := leash.GetBalance(alice, "ugnot") + leash.GetBalance(bob, "ugnot")
	tokSum := leash.GetBalance(alice, lshusd.Key) + leash.GetBalance(bob, lshusd.Key)
	println("ugnot", gnotSum, bank.GetCoins(vault).AmountOf("ugnot"))
	println("lshUSD", tokSum, lshusd.BalanceOf(vault))
	println("shop", bank.GetCoins(shop), lshusd.BalanceOf(shop))
}

// Output:
// ugnot 250 250
// lshUSD 589 589
// shop 330ugnot 477
