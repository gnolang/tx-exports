// PKGPATH: gno.land/r/akkadia/beta/msm_events
package msm_events

import (
	"testing"

	"gno.land/r/akkadia/beta/msm"
	"gno.land/r/akkadia/beta/admin"
)

func main(cur realm) {
	caller := address("g1v938g3tkv4h8gstyd45kuh6lta047h6lx2s576")
	testing.SetOriginCaller(admin.GetAdmin())
	testing.SetRealm(testing.NewUserRealm(admin.GetAdmin()))
	admin.TransferAdmin(cross(cur), caller)
	testing.SetOriginCaller(caller)
	testing.SetRealm(testing.NewUserRealm(caller))
	admin.AcceptAdmin(cross(cur))
	msm.Mint(cross(cur), caller, 10)
	msm.SetFrozen(cross(cur), false) // No event for the initial value.
	msm.SetFrozen(cross(cur), true)
	msm.SetFrozen(cross(cur), true) // No duplicate event.
	msm.SetFrozen(cross(cur), false)
	println(msm.TotalSupply(), msm.IsFrozen())
}

// Output:
// 10 false

// Events:
// [
//   {
//     "type": "TransferAdmin",
//     "attrs": [
//       {
//         "key": "from",
//         "value": ""
//       },
//       {
//         "key": "to",
//         "value": "g1v938g3tkv4h8gstyd45kuh6lta047h6lx2s576"
//       }
//     ],
//     "pkg_path": "gno.land/r/akkadia/beta/admin"
//   },
//   {
//     "type": "AcceptAdmin",
//     "attrs": [
//       {
//         "key": "from",
//         "value": ""
//       },
//       {
//         "key": "to",
//         "value": "g1v938g3tkv4h8gstyd45kuh6lta047h6lx2s576"
//       }
//     ],
//     "pkg_path": "gno.land/r/akkadia/beta/admin"
//   },
//   {
//     "type": "Transfer",
//     "attrs": [
//       {
//         "key": "token",
//         "value": "gno.land/r/akkadia/beta/msm.msm.0000000"
//       },
//       {
//         "key": "from",
//         "value": ""
//       },
//       {
//         "key": "to",
//         "value": "g1v938g3tkv4h8gstyd45kuh6lta047h6lx2s576"
//       },
//       {
//         "key": "value",
//         "value": "10"
//       }
//     ],
//     "pkg_path": "gno.land/p/nt/grc20/v0"
//   },
//   {
//     "type": "FrozenChanged",
//     "attrs": [
//       {
//         "key": "executor",
//         "value": "g1v938g3tkv4h8gstyd45kuh6lta047h6lx2s576"
//       },
//       {
//         "key": "previous",
//         "value": "false"
//       },
//       {
//         "key": "frozen",
//         "value": "true"
//       }
//     ],
//     "pkg_path": "gno.land/r/akkadia/beta/msm"
//   },
//   {
//     "type": "FrozenChanged",
//     "attrs": [
//       {
//         "key": "executor",
//         "value": "g1v938g3tkv4h8gstyd45kuh6lta047h6lx2s576"
//       },
//       {
//         "key": "previous",
//         "value": "true"
//       },
//       {
//         "key": "frozen",
//         "value": "false"
//       }
//     ],
//     "pkg_path": "gno.land/r/akkadia/beta/msm"
//   }
// ]
