// PKGPATH: gno.land/r/test/postpickup
package postpickup

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	stampback "gno.land/r/g107eem5jpqrklstpwgdhn5mh0acp67zd49h3vfx/stampback/v1"
)

var (
	alice   = testutils.TestAddress("alice")
	bob     = testutils.TestAddress("bob")
	mallory = testutils.TestAddress("mallory")
)

// Alice leaves a postcard for Bob; Bob picks it up. Storage returns to
// where it started, less the few bytes the id counter and totals keep.
func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := stampback.Post(cross(cur), bob, "Saved you a seat by the fire.", 72)
	testing.SetRealm(testing.NewUserRealm(bob))
	stampback.PickUp(cross(cur), id)
	_, ok := stampback.Get(bob, id)
	println(id, ok)
}

// Output:
// 1 false

// Events:
// [
//   {
//     "type": "Posted",
//     "attrs": [
//       {
//         "key": "id",
//         "value": "1"
//       },
//       {
//         "key": "to",
//         "value": "g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu"
//       },
//       {
//         "key": "from",
//         "value": "g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh"
//       },
//       {
//         "key": "byRealm",
//         "value": "false"
//       },
//       {
//         "key": "expires",
//         "value": "1234827090"
//       }
//     ],
//     "pkg_path": "gno.land/r/g107eem5jpqrklstpwgdhn5mh0acp67zd49h3vfx/stampback/v1"
//   },
//   {
//     "type": "PickedUp",
//     "attrs": [
//       {
//         "key": "id",
//         "value": "1"
//       },
//       {
//         "key": "to",
//         "value": "g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu"
//       },
//       {
//         "key": "from",
//         "value": "g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh"
//       }
//     ],
//     "pkg_path": "gno.land/r/g107eem5jpqrklstpwgdhn5mh0acp67zd49h3vfx/stampback/v1"
//   }
// ]

// Gas:
// 8389456

// Storage:
// gno.land/r/g107eem5jpqrklstpwgdhn5mh0acp67zd49h3vfx/stampback/v1: 31
// gno.land/r/test/postpickup: 0
