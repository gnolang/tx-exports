// PKGPATH: gno.land/r/test/ladder
package ladder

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
	a := stampback.Post(cross(cur), bob, "first", 1)
	b := stampback.Post(cross(cur), bob, "second", 1)
	testing.SkipHeights(720)
	stampback.Reclaim(cross(cur), bob, a) // the sender, at expiry
	testing.SkipHeights(24 * 720)
	testing.SetRealm(testing.NewUserRealm(mallory))
	stampback.Sweep(cross(cur), bob, b) // anyone, at expiry + 24 h
	println(stampback.Waiting(bob))
}

// Output:
// 0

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
//         "value": "1234571490"
//       }
//     ],
//     "pkg_path": "gno.land/r/g107eem5jpqrklstpwgdhn5mh0acp67zd49h3vfx/stampback/v1"
//   },
//   {
//     "type": "Posted",
//     "attrs": [
//       {
//         "key": "id",
//         "value": "2"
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
//         "value": "1234571490"
//       }
//     ],
//     "pkg_path": "gno.land/r/g107eem5jpqrklstpwgdhn5mh0acp67zd49h3vfx/stampback/v1"
//   },
//   {
//     "type": "Reclaimed",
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
//   },
//   {
//     "type": "Swept",
//     "attrs": [
//       {
//         "key": "id",
//         "value": "2"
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
//         "key": "by",
//         "value": "g1d4skcmr0wfu47h6lta047h6lta047h6lz9cwc9"
//       }
//     ],
//     "pkg_path": "gno.land/r/g107eem5jpqrklstpwgdhn5mh0acp67zd49h3vfx/stampback/v1"
//   }
// ]

// Gas:
// 9858177

// Storage:
// gno.land/r/g107eem5jpqrklstpwgdhn5mh0acp67zd49h3vfx/stampback/v1: 36
// gno.land/r/test/ladder: 0
