// PKGPATH: gno.land/r/nym-leash001/test

package test

import (
	"chain"
	"chain/banker"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	leash "gno.land/r/nym-leash001/leash/v1"
)

func main(cur realm) {
	alice := testutils.TestAddress("alice")
	agent := testutils.TestAddress("agent")
	shop := testutils.TestAddress("shop")
	vault := chain.PackageAddress("gno.land/r/nym-leash001/leash/v1")
	bank := banker.NewReadonlyBanker()
	now := time.Now().Unix()

	testing.IssueCoins(vault, chain.Coins{{"ugnot", 1000}})
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	testing.SetRealm(testing.NewUserRealm(alice))
	leash.Deposit(cross(cur))
	leash.SetAllowance(cross(cur), agent, "ugnot", 500, 3600, 0, 0, []address{shop})

	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(agent))
	leash.Spend(cross(cur), "ugnot", shop, 200, "coffee", now)
	println(leash.GetBalance(alice, "ugnot"), bank.GetCoins(shop), bank.GetCoins(vault))
	println(leash.GetAllowance(agent, "ugnot"))
}

// Output:
// 800 200ugnot 800ugnot
// {"owner":"g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh","agent":"g1v9nk2mn5ta047h6lta047h6lta047h6lphdy24","token":"ugnot","perPeriod":"500","periodSec":"3600","perTxCap":"0","expiresAt":"0","recipients":["g1wd5x7uzlta047h6lta047h6lta047h6lw8qs6c"],"spent":"200","remaining":"300","windowEnd":"1234571490"}

// Events:
// [
//   {
//     "type": "Deposited",
//     "attrs": [
//       {
//         "key": "owner",
//         "value": "g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh"
//       },
//       {
//         "key": "token",
//         "value": "ugnot"
//       },
//       {
//         "key": "amount",
//         "value": "1000"
//       }
//     ],
//     "pkg_path": "gno.land/r/nym-leash001/leash/v1"
//   },
//   {
//     "type": "AllowanceSet",
//     "attrs": [
//       {
//         "key": "owner",
//         "value": "g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh"
//       },
//       {
//         "key": "agent",
//         "value": "g1v9nk2mn5ta047h6lta047h6lta047h6lphdy24"
//       },
//       {
//         "key": "token",
//         "value": "ugnot"
//       },
//       {
//         "key": "perPeriod",
//         "value": "500"
//       },
//       {
//         "key": "periodSec",
//         "value": "3600"
//       },
//       {
//         "key": "perTxCap",
//         "value": "0"
//       },
//       {
//         "key": "expiresAt",
//         "value": "0"
//       }
//     ],
//     "pkg_path": "gno.land/r/nym-leash001/leash/v1"
//   },
//   {
//     "type": "Spent",
//     "attrs": [
//       {
//         "key": "owner",
//         "value": "g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh"
//       },
//       {
//         "key": "agent",
//         "value": "g1v9nk2mn5ta047h6lta047h6lta047h6lphdy24"
//       },
//       {
//         "key": "token",
//         "value": "ugnot"
//       },
//       {
//         "key": "to",
//         "value": "g1wd5x7uzlta047h6lta047h6lta047h6lw8qs6c"
//       },
//       {
//         "key": "amount",
//         "value": "200"
//       },
//       {
//         "key": "memo",
//         "value": "coffee"
//       },
//       {
//         "key": "windowSpent",
//         "value": "200"
//       },
//       {
//         "key": "windowEnd",
//         "value": "1234571490"
//       }
//     ],
//     "pkg_path": "gno.land/r/nym-leash001/leash/v1"
//   }
// ]
