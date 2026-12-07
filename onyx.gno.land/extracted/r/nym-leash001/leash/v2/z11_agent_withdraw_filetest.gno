// PKGPATH: gno.land/r/nym-leash001/test

package test

import (
	"chain"
	"testing"

	"gno.land/p/nt/testutils/v0"
	leash "gno.land/r/nym-leash001/leash/v2"
)

func main(cur realm) {
	alice := testutils.TestAddress("alice")
	vault := chain.PackageAddress("gno.land/r/nym-leash001/leash/v2")
	agent := testutils.TestAddress("agent")
	testing.IssueCoins(vault, chain.Coins{{"ugnot", 500}})
	testing.SetOriginSend(chain.Coins{{"ugnot", 500}})
	testing.SetRealm(testing.NewUserRealm(alice))
	leash.Deposit(cross(cur))
	testing.SetRealm(testing.NewUserRealm(agent))
	leash.Withdraw(cross(cur), 1)
}

// Error:
// ErrInsufficient: owner balance does not cover the amount
