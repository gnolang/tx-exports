// PKGPATH: gno.land/r/nym-leash001/test

package test

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	leash "gno.land/r/nym-leash001/leash/v1"
	"gno.land/r/nym-leash001/lshusd"
)

func main(cur realm) {
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	agent := testutils.TestAddress("agent")
	testing.SetRealm(testing.NewUserRealm(alice))
	leash.SetAllowance(cross(cur), agent, "ugnot", 1000, 3600, 0, 0, nil)
	leash.SetAllowance(cross(cur), agent, lshusd.Key, 2000, 3600, 0, 0, nil)
	leash.RevokeAll(cross(cur), agent)
	testing.SetRealm(testing.NewUserRealm(bob))
	leash.SetAllowance(cross(cur), agent, "ugnot", 300, 60, 0, 0, nil)
	println(leash.GetAllowance(agent, "ugnot"))
}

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
//         "value": "1000"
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
//         "value": "2000"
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
//     "type": "Revoked",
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
//         "value": "*"
//       }
//     ],
//     "pkg_path": "gno.land/r/nym-leash001/leash/v1"
//   },
//   {
//     "type": "AllowanceSet",
//     "attrs": [
//       {
//         "key": "owner",
//         "value": "g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu"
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
//         "value": "300"
//       },
//       {
//         "key": "periodSec",
//         "value": "60"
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
//   }
// ]

// Output:
// {"owner":"g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu","agent":"g1v9nk2mn5ta047h6lta047h6lta047h6lphdy24","token":"ugnot","perPeriod":"300","periodSec":"60","perTxCap":"0","expiresAt":"0","recipients":[],"spent":"0","remaining":"300","windowEnd":"1234567950"}
