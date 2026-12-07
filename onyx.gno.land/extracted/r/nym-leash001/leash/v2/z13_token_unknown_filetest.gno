// PKGPATH: gno.land/r/nym-leash001/test

package test

import (
	"chain"
	"testing"

	"gno.land/p/nt/testutils/v0"
	leash "gno.land/r/nym-leash001/leash/v2"
	"gno.land/r/nym-leash001/lshusd"
)

func main(cur realm) {
	alice := testutils.TestAddress("alice")
	vault := chain.PackageAddress("gno.land/r/nym-leash001/leash/v2")
	testing.SetRealm(testing.NewUserRealm(alice))
	lshusd.Faucet(cross(cur))
	lshusd.Approve(cross(cur), vault, 400_000_000)
	leash.DepositToken(cross(cur), "gno.land/r/x/fake.FAKE", 1)
}

// Error:
// ErrUnknownToken: token is not supported by this vault
