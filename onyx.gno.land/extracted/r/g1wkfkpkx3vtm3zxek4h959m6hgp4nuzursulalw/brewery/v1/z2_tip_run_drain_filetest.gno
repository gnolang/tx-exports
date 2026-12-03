// PKGPATH: gno.land/r/test
package test

import (
	"chain"
	"chain/runtime"
	"testing"

	"gno.land/p/nt/testutils/v0"

	brewery "gno.land/r/g1wkfkpkx3vtm3zxek4h959m6hgp4nuzursulalw/brewery/v1"
)

var (
	alice    = testutils.TestAddress("alice")
	mallory  = testutils.TestAddress("mallory")
	brewery_ = chain.PackageAddress("gno.land/r/g1wkfkpkx3vtm3zxek4h959m6hgp4nuzursulalw/brewery/v1")
)

// Under MsgRun the send envelope stays with the signer (pkgAddr == caller),
// yet OriginSend still reports it and IsUser() accepts the /e/<addr>/run
// realm. Tip must refuse it, or it pays the brewer out of whatever the realm
// holds, once per call. Reproduced on a gnodev v1.8.0-rc.1 node: one run
// with -send 1000000ugnot and five Tip calls moved 5 GNOT that had been
// bank-sent to the realm into the brewer's wallet.
func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(mallory))
	brewery.Brew(cross(cur), "k", "ceghin")
	testing.IssueCoins(brewery_, chain.Coins{{"ugnot", 5_000_000}}) // stray coins

	testing.SetOriginCaller(alice)
	testing.SetOriginSend(chain.Coins{{"ugnot", 1_000_000}})
	testing.SetRealm(runtime.NewRealm(alice, "gno.land/e/"+alice.String()+"/run"))
	brewery.Tip(cross(cur), 1)
}

// Error:
// Tip must be a direct call from the tipper's wallet; scripts and realms are refused
