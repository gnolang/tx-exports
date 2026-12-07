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
	vault := chain.PackageAddress("gno.land/r/nym-leash001/leash/v1")
	testing.SetRealm(testing.NewUserRealm(alice))
	lshusd.Faucet(cross(cur))
	lshusd.Approve(cross(cur), vault, 400_000_000)
	leash.DepositToken(cross(cur), lshusd.Key, 400_000_000)
	leash.WithdrawToken(cross(cur), lshusd.Key, 400_000_001)
}

// Error:
// ErrInsufficient: owner balance does not cover the amount
