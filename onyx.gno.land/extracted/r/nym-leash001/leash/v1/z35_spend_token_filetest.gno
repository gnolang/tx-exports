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
	shop := testutils.TestAddress("shop")
	vault := chain.PackageAddress("gno.land/r/nym-leash001/leash/v1")
	now := time.Now().Unix()

	testing.SetRealm(testing.NewUserRealm(alice))
	lshusd.Faucet(cross(cur))
	lshusd.Approve(cross(cur), vault, 1000)
	leash.DepositToken(cross(cur), lshusd.Key, 1000)
	leash.SetAllowance(cross(cur), agent, lshusd.Key, 500, 3600, 0, 0, []address{shop})

	testing.SetRealm(testing.NewUserRealm(agent))
	leash.Spend(cross(cur), lshusd.Key, shop, 200, "api call", now)
	println(leash.GetBalance(alice, lshusd.Key), lshusd.BalanceOf(shop), lshusd.BalanceOf(vault))
	println(leash.GetAllowance(agent, lshusd.Key))
}

// Output:
// 800 200 800
// {"owner":"g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh","agent":"g1v9nk2mn5ta047h6lta047h6lta047h6lphdy24","token":"gno.land/r/nym-leash001/lshusd.lshUSD","perPeriod":"500","periodSec":"3600","perTxCap":"0","expiresAt":"0","recipients":["g1wd5x7uzlta047h6lta047h6lta047h6lw8qs6c"],"spent":"200","remaining":"300","windowEnd":"1234571490"}

// Events:
// [
//   {
//     "type": "Transfer",
//     "attrs": [
//       {
//         "key": "token",
//         "value": "gno.land/r/nym-leash001/lshusd.lshUSD.0000000"
//       },
//       {
//         "key": "from",
//         "value": ""
//       },
//       {
//         "key": "to",
//         "value": "g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh"
//       },
//       {
//         "key": "value",
//         "value": "1000000000"
//       }
//     ],
//     "pkg_path": "gno.land/p/nt/grc20/v0"
//   },
//   {
//     "type": "Approval",
//     "attrs": [
//       {
//         "key": "token",
//         "value": "gno.land/r/nym-leash001/lshusd.lshUSD.0000000"
//       },
//       {
//         "key": "owner",
//         "value": "g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh"
//       },
//       {
//         "key": "spender",
//         "value": "g1wh2g3sszqrxll8t6ngqpax6p0whqg3wms0lcrs"
//       },
//       {
//         "key": "value",
//         "value": "1000"
//       }
//     ],
//     "pkg_path": "gno.land/p/nt/grc20/v0"
//   },
//   {
//     "type": "Transfer",
//     "attrs": [
//       {
//         "key": "token",
//         "value": "gno.land/r/nym-leash001/lshusd.lshUSD.0000000"
//       },
//       {
//         "key": "from",
//         "value": "g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh"
//       },
//       {
//         "key": "to",
//         "value": "g1wh2g3sszqrxll8t6ngqpax6p0whqg3wms0lcrs"
//       },
//       {
//         "key": "value",
//         "value": "1000"
//       }
//     ],
//     "pkg_path": "gno.land/p/nt/grc20/v0"
//   },
//   {
//     "type": "Deposited",
//     "attrs": [
//       {
//         "key": "owner",
//         "value": "g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh"
//       },
//       {
//         "key": "token",
//         "value": "gno.land/r/nym-leash001/lshusd.lshUSD"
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
//         "value": "gno.land/r/nym-leash001/lshusd.lshUSD"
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
//     "type": "Transfer",
//     "attrs": [
//       {
//         "key": "token",
//         "value": "gno.land/r/nym-leash001/lshusd.lshUSD.0000000"
//       },
//       {
//         "key": "from",
//         "value": "g1wh2g3sszqrxll8t6ngqpax6p0whqg3wms0lcrs"
//       },
//       {
//         "key": "to",
//         "value": "g1wd5x7uzlta047h6lta047h6lta047h6lw8qs6c"
//       },
//       {
//         "key": "value",
//         "value": "200"
//       }
//     ],
//     "pkg_path": "gno.land/p/nt/grc20/v0"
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
//         "value": "gno.land/r/nym-leash001/lshusd.lshUSD"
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
//         "value": "api call"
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
