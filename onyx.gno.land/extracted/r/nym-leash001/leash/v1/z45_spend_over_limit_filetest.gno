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
	testing.IssueCoins(vault, chain.Coins{{"ugnot", 1000}})
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	testing.SetRealm(testing.NewUserRealm(alice))
	leash.Deposit(cross(cur))
	leash.SetAllowance(cross(cur), agent, "ugnot", 500, 3600, 0, 0, nil)
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(agent))
	leash.Spend(cross(cur), "ugnot", shop, 300, "", 0)
	leash.Spend(cross(cur), "ugnot", shop, 300, "", 0)
}

// Error:
// ErrOverLimit: amount is over the per-period limit
