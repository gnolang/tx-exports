// Does not cover a non-owner account calling Withdraw (guestbook_test.gno); it shows the owner cannot withdraw through a realm the owner calls.

// PKGPATH: gno.land/r/test/relay
package relay

import (
	"chain"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/nym-mugam001/guestbook/v1"
)

func main(cur realm) {
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.IssueCoins(chain.PackageAddress("gno.land/r/nym-mugam001/guestbook/v1"), chain.Coins{{"ugnot", 5000}})
	testing.SetOriginSend(chain.Coins{{"ugnot", 5000}})
	guestbook.Sign(cross(cur), "a tip for the owner")
	println(guestbook.TotalTips())

	// The owner signs the transaction and calls this realm, which calls Withdraw.
	testing.SetOriginCaller(guestbook.Owner())
	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/relay"))
	guestbook.Withdraw(cross(cur))
}

// Output:
// 5000

// Error:
// guestbook: Withdraw must be called directly from the owner's account, not through a realm
