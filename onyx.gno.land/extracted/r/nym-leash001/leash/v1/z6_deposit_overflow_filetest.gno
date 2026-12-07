// PKGPATH: gno.land/r/nym-leash001/test

package test

import (
	"chain"
	"math"
	"testing"

	"gno.land/p/nt/testutils/v0"
	leash "gno.land/r/nym-leash001/leash/v1"
)

func main(cur realm) {
	alice := testutils.TestAddress("alice")
	vault := chain.PackageAddress("gno.land/r/nym-leash001/leash/v1")
	testing.IssueCoins(vault, chain.Coins{{"ugnot", math.MaxInt64}})
	testing.SetOriginSend(chain.Coins{{"ugnot", math.MaxInt64}})
	testing.SetRealm(testing.NewUserRealm(alice))
	leash.Deposit(cross(cur))
	println(leash.GetBalance(alice, "ugnot"))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1}})
	leash.Deposit(cross(cur))
}

// Output:
// 9223372036854775807

// Error:
// ErrOverflow: balance would overflow int64
