// PKGPATH: gno.land/r/nym-leash001/test

package test

import (
	"chain"
	"testing"

	leash "gno.land/r/nym-leash001/leash/v2"
)

func main(cur realm) {
	vault := chain.PackageAddress("gno.land/r/nym-leash001/leash/v2")
	testing.IssueCoins(vault, chain.Coins{{"ugnot", 500}})
	testing.SetOriginSend(chain.Coins{{"ugnot", 500}})
	leash.Deposit(cross(cur))
}

// Error:
// ErrNotUser: must be called directly by a user account
