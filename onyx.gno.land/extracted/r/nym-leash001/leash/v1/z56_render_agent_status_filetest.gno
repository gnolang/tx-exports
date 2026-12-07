// PKGPATH: gno.land/r/nym-leash001/test

package test

import (
	"chain"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	leash "gno.land/r/nym-leash001/leash/v1"
	"gno.land/r/nym-leash001/lshusd"
)

func main(cur realm) {
	alice := testutils.TestAddress("alice")
	agent := testutils.TestAddress("agent")
	revoked := testutils.TestAddress("agentA")
	stranger := testutils.TestAddress("bob")
	shop := testutils.TestAddress("shop")
	vault := chain.PackageAddress("gno.land/r/nym-leash001/leash/v1")
	now := time.Now().Unix()

	testing.IssueCoins(vault, chain.Coins{{"ugnot", 1000}})
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	testing.SetRealm(testing.NewUserRealm(alice))
	leash.Deposit(cross(cur))
	testing.SetOriginSend(nil)
	leash.SetAllowance(cross(cur), agent, "ugnot", 1000, 3600, 0, 0, nil)
	leash.SetAllowance(cross(cur), agent, lshusd.Key, 500, 3600, 0, now+100, nil)
	leash.SetAllowance(cross(cur), revoked, "ugnot", 1000, 3600, 0, 0, nil)
	leash.Revoke(cross(cur), revoked, "ugnot")

	testing.SetRealm(testing.NewUserRealm(agent))
	leash.Spend(cross(cur), "ugnot", shop, 1000, "", 0)
	testing.SkipHeights(30)

	println(leash.Render("agent/" + agent.String()))
	println(leash.Render("agent/" + revoked.String()))
	println(leash.Render("agent/" + stranger.String()))
}

// Output:
// # Agent g1v9nk2mn5ta047h6lta047h6lta047h6lphdy24
//
// Owner: [g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh](/r/nym-leash001/leash/v1:owner/g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh)
//
// ## GNOT
//
// | | Amount | Base units |
// |---|---|---|
// | Per period | 0.001 | 1000 |
// | Spent this window | 0.001 | 1000 |
// | Remaining | 0 | 0 |
// | Per-transfer cap | none | |
//
// - Period: 3600 seconds
// - Window ends: 1234571490 (2009-02-14 00:31:30 UTC)
// - Expires: none
// - Recipients: any
// - Status: limit reached
//
// ## lshUSD
//
// | | Amount | Base units |
// |---|---|---|
// | Per period | 0.0005 | 500 |
// | Spent this window | 0 | 0 |
// | Remaining | 0.0005 | 500 |
// | Per-transfer cap | none | |
//
// - Period: 3600 seconds
// - Window ends: 1234571490 (2009-02-14 00:31:30 UTC)
// - Expires: 1234567990 (2009-02-13 23:33:10 UTC)
// - Recipients: any
// - Status: expired
//
//
// # Agent g1v9nk2mn5g9047h6lta047h6lta047h6lwwt6rc
//
// Owner: [g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh](/r/nym-leash001/leash/v1:owner/g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh)
//
// No allowances.
//
// # Agent g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu
//
// No allowances.
//
