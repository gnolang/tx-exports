// PKGPATH: gno.land/r/nym-leash001/test

package test

import (
	"chain"
	"testing"

	"gno.land/p/nt/testutils/v0"
	leash "gno.land/r/nym-leash001/leash/v1"
)

func main(cur realm) {
	alice := testutils.TestAddress("alice")
	agent := testutils.TestAddress("agent")
	shop := testutils.TestAddress("shop")
	vault := chain.PackageAddress("gno.land/r/nym-leash001/leash/v1")
	testing.IssueCoins(vault, chain.Coins{{"ugnot", 100}})
	testing.SetOriginSend(chain.Coins{{"ugnot", 100}})
	testing.SetRealm(testing.NewUserRealm(alice))
	leash.Deposit(cross(cur))
	leash.SetAllowance(cross(cur), agent, "ugnot", 1000, 3600, 0, 0, nil)
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(agent))
	leash.Spend(cross(cur), "ugnot", shop, 200, "", 0)
}

// Error:
// ErrInsufficient: owner balance does not cover the amount
