// PKGPATH: gno.land/r/nym-leash001/test

package test

import (
	"chain"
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

	println(leash.Render(""))
}

// Output:
// # Leash
//
// A vault for AI agent spending. An owner deposits GNOT or a listed token and gives each agent an allowance: a limit per period, with an optional per-transfer cap, expiry and recipient list. An agent can only pay out through `Spend`, which refuses anything over its allowance.
//
// - Owners: 2
// - Agents: 2
//
// ## Deposits
//
// | Token | Amount | Base units |
// |---|---|---|
// | GNOT | 0.00025 | 250 |
// | lshUSD | 0.000589 | 589 |
//
// ## Pages
//
// - `:owner/<address>`: an owner's balances and agents
// - `:agent/<address>`: an agent's allowances and what is left this window
//
