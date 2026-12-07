// PKGPATH: gno.land/r/nym-leash001/test

package test

import (
	"chain"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	leash "gno.land/r/nym-leash001/leash/v2"
	"gno.land/r/nym-leash001/lshusd"
)

func main(cur realm) {
	alice := testutils.TestAddress("alice")
	agent := testutils.TestAddress("agent")
	shop := testutils.TestAddress("shop")
	cafe := testutils.TestAddress("cafe")
	vault := chain.PackageAddress("gno.land/r/nym-leash001/leash/v2")
	now := time.Now().Unix()

	testing.IssueCoins(vault, chain.Coins{{"ugnot", 10_000_000}})
	testing.SetOriginSend(chain.Coins{{"ugnot", 10_000_000}})
	testing.SetRealm(testing.NewUserRealm(alice))
	leash.Deposit(cross(cur))
	testing.SetOriginSend(nil)
	leash.SetAllowance(cross(cur), agent, "ugnot", 5_000_000, 3600, 1_000_000, now+86400, shop.String()+","+cafe.String())
	leash.SetAllowance(cross(cur), agent, lshusd.Key, 20_000_000, 86400, 0, 0, "")

	testing.SetRealm(testing.NewUserRealm(agent))
	leash.Spend(cross(cur), "ugnot", shop, 750_000, "", 0)

	println(leash.Render("agent/" + agent.String()))
}

// Output:
// # Agent g1v9nk2mn5ta047h6lta047h6lta047h6lphdy24
//
// Owner: [g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh](/r/nym-leash001/leash/v2:owner/g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh)
//
// ## GNOT
//
// | | Amount | Base units |
// |---|---|---|
// | Per period | 5 | 5000000 |
// | Spent this window | 0.75 | 750000 |
// | Remaining | 4.25 | 4250000 |
// | Per-transfer cap | 1 | 1000000 |
//
// - Period: 3600 seconds
// - Window ends: 1234571490 (2009-02-14 00:31:30 UTC)
// - Expires: 1234654290 (2009-02-14 23:31:30 UTC)
// - Recipients: `g1wd5x7uzlta047h6lta047h6lta047h6lw8qs6c`, `g1vdskve2lta047h6lta047h6lta047h6lyppffe`
// - Status: active
//
// ## lshUSD
//
// | | Amount | Base units |
// |---|---|---|
// | Per period | 20 | 20000000 |
// | Spent this window | 0 | 0 |
// | Remaining | 20 | 20000000 |
// | Per-transfer cap | none | |
//
// - Period: 86400 seconds
// - Window ends: 1234654290 (2009-02-14 23:31:30 UTC)
// - Expires: none
// - Recipients: any
// - Status: active
//
