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
	testing.SetOriginSend(chain.Coins{{"foo", 100}, {"ugnot", 100}})
	testing.SetRealm(testing.NewUserRealm(alice))
	leash.Deposit(cross(cur))
}

// Error:
// ErrBadDenom: only ugnot can be deposited
