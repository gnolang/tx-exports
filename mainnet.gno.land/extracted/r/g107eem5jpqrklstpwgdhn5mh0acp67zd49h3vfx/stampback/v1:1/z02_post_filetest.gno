// PKGPATH: gno.land/r/test/postonly
package postonly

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

func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(alice))
	println(stampback.Post(cross(cur), bob, "Saved you a seat by the fire.", 72))
}

// Output:
// 1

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
//   }
// ]

// Gas:
// 6778246

// Storage:
// gno.land/r/g107eem5jpqrklstpwgdhn5mh0acp67zd49h3vfx/stampback/v1: 1183
// gno.land/r/test/postonly: 0
