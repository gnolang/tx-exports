// Does not cover a non-owner account calling Sweep (guestbook_test.gno); it shows the owner cannot sweep through a realm the owner calls.

// PKGPATH: gno.land/r/test/relay
package relay

import (
	"chain"
	"chain/banker"
	"testing"

	"gno.land/r/nym-mugam001/guestbook/v1"
)

func main(cur realm) {
	book := chain.PackageAddress("gno.land/r/nym-mugam001/guestbook/v1")
	testing.IssueCoins(book, chain.Coins{{"ugnot", 5000}})
	println(banker.NewReadonlyBanker().GetCoin(book, "ugnot"))

	// The owner signs the transaction and calls this realm, which calls Sweep.
	testing.SetOriginCaller(guestbook.Owner())
	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/relay"))
	guestbook.Sweep(cross(cur))
}

// Output:
// 5000

// Error:
// guestbook: Sweep must be called directly from the owner's account, not through a realm
