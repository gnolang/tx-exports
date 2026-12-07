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
	vault := chain.PackageAddress("gno.land/r/nym-leash001/leash/v1")
	println("alice", alice)
	println("bob", bob)
	println("agentA", agentA)
	println("agentB", agentB)
	println()

	testing.IssueCoins(vault, chain.Coins{{"ugnot", 1_500_000}})
	testing.SetOriginSend(chain.Coins{{"ugnot", 1_500_000}})
	testing.SetRealm(testing.NewUserRealm(alice))
	leash.Deposit(cross(cur))
	testing.SetOriginSend(nil)
	lshusd.Faucet(cross(cur))
	lshusd.Approve(cross(cur), vault, 2_000_000)
	leash.DepositToken(cross(cur), lshusd.Key, 2_000_000)
	leash.SetAllowance(cross(cur), agentB, "ugnot", 1000, 3600, 0, 0, nil)
	leash.SetAllowance(cross(cur), agentA, lshusd.Key, 1000, 3600, 0, 0, nil)

	println(leash.Render("owner/" + alice.String()))
	println(leash.Render("owner/" + bob.String()))
}

// Output:
// alice g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh
// bob g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu
// agentA g1v9nk2mn5g9047h6lta047h6lta047h6lwwt6rc
// agentB g1v9nk2mn5gf047h6lta047h6lta047h6lxhhswc
//
// # Owner g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh
//
// [Leash home](/r/nym-leash001/leash/v1)
//
// ## Balances
//
// | Token | Amount | Base units |
// |---|---|---|
// | GNOT | 1.5 | 1500000 |
// | lshUSD | 2 | 2000000 |
//
// ## Agents
//
// - [g1v9nk2mn5g9047h6lta047h6lta047h6lwwt6rc](/r/nym-leash001/leash/v1:agent/g1v9nk2mn5g9047h6lta047h6lta047h6lwwt6rc)
// - [g1v9nk2mn5gf047h6lta047h6lta047h6lxhhswc](/r/nym-leash001/leash/v1:agent/g1v9nk2mn5gf047h6lta047h6lta047h6lxhhswc)
//
// # Owner g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu
//
// [Leash home](/r/nym-leash001/leash/v1)
//
// ## Balances
//
// No balances.
//
// ## Agents
//
// No agents.
