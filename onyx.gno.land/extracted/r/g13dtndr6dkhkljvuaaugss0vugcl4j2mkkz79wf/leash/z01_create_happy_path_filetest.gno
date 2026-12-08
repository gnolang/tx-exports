// PKGPATH: gno.land/r/test/z01
package z01

import (
	"chain"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/g13dtndr6dkhkljvuaaugss0vugcl4j2mkkz79wf/leash"
)

var (
	owner     = testutils.TestAddress("owner")
	agent     = testutils.TestAddress("agent")
	stranger  = testutils.TestAddress("stranger")
	vendor    = testutils.TestAddress("vendor")
	realmAddr = chain.PackageAddress("gno.land/r/g13dtndr6dkhkljvuaaugss0vugcl4j2mkkz79wf/leash")
)

// deposit sets the tx envelope AND issues the coins to the realm (the bank side
// of a real deposit; env-notes §2.8). Without the bank side assertSolvent panics.
func deposit(amt int64) {
	coins := chain.Coins{{Denom: "ugnot", Amount: amt}}
	testing.SetOriginSend(coins)
	testing.IssueCoins(realmAddr, coins)
}

// noCoins clears the envelope before non-deposit calls.
func noCoins() { testing.SetOriginSend(chain.Coins{}) }

func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(owner))
	deposit(50_000_000)
	id := leash.Create(cross(cur), string(agent), 5_000_000, 15_000_000, 3600, 10, 3, 604800)
	println(id)
	ok, detail := leash.Invariant()
	println(ok, detail)
	println(leash.Summary(id))
}

// Events:
// [
//   {
//     "type": "LeashCreated",
//     "attrs": [
//       {
//         "key": "id",
//         "value": "1"
//       },
//       {
//         "key": "owner",
//         "value": "g1damkuetjta047h6lta047h6lta047h6lwwxf76"
//       },
//       {
//         "key": "agent",
//         "value": "g1v9nk2mn5ta047h6lta047h6lta047h6lphdy24"
//       },
//       {
//         "key": "deposit",
//         "value": "50000000"
//       }
//     ],
//     "pkg_path": "gno.land/r/g13dtndr6dkhkljvuaaugss0vugcl4j2mkkz79wf/leash"
//   }
// ]

// Output:
// 1
// true sum=50000000;locked=50000000;bank=50000000;mandates=1
// id=1;status=active;pause_cause=;owner=g1damkuetjta047h6lta047h6lta047h6lwwxf76;agent=g1v9nk2mn5ta047h6lta047h6lta047h6lphdy24;balance=50000000;window_spent=0;window_cap=15000000;per_tx_cap=5000000;window_secs=3600;tx_in_window=0;max_tx=10;denials_in_window=0;trip_after=3;expires_unix=1235172690;total_spent=0;spend_count=0;total_denied=0;blocked_inactive=0;payees=0
