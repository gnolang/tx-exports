// PKGPATH: gno.land/r/nym-leash001/test

package test

import (
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	leash "gno.land/r/nym-leash001/leash/v2"
)

func main(cur realm) {
	alice := testutils.TestAddress("alice")
	agent := testutils.TestAddress("agent")
	shop := testutils.TestAddress("shop")
	cafe := testutils.TestAddress("cafe")
	now := time.Now().Unix()
	println(now)
	testing.SetRealm(testing.NewUserRealm(alice))
	leash.SetAllowance(cross(cur), agent, "ugnot", 5000, 3600, 1000, now+86400, shop.String()+","+cafe.String())
	println(leash.GetAllowance(agent, "ugnot"))
}

// Output:
// 1234567890
// {"owner":"g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh","agent":"g1v9nk2mn5ta047h6lta047h6lta047h6lphdy24","token":"ugnot","perPeriod":"5000","periodSec":"3600","perTxCap":"1000","expiresAt":"1234654290","recipients":["g1wd5x7uzlta047h6lta047h6lta047h6lw8qs6c","g1vdskve2lta047h6lta047h6lta047h6lyppffe"],"spent":"0","remaining":"5000","windowEnd":"1234571490"}

// Events:
// [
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
//         "value": "5000"
//       },
//       {
//         "key": "periodSec",
//         "value": "3600"
//       },
//       {
//         "key": "perTxCap",
//         "value": "1000"
//       },
//       {
//         "key": "expiresAt",
//         "value": "1234654290"
//       }
//     ],
//     "pkg_path": "gno.land/r/nym-leash001/leash/v2"
//   }
// ]
