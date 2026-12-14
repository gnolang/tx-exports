// PKGPATH: gno.land/r/demo/kittyevents

// This filetest pins the kitty realm's event schema: the event names, their
// attribute keys and the order they are emitted in. A renamed key or a
// dropped emit fails it.
package kittyevents

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/g14gtf8hpxvcle0nz7eeed43vv3ejzmu66lvqw0l/kitty"
)

func main(cur realm) {
	ada := testutils.TestAddress("ada")
	bo := testutils.TestAddress("bo")

	testing.SetRealm(testing.NewUserRealm(ada))
	id := kitty.NewKitty(cross(cur), "Weekend", "ada", string(bo)+":bo")
	kitty.AddExpense(cross(cur), id, "10", "", "all", "groceries") // #1: bo owes ada 5
	pay := kitty.RecordPayment(cross(cur), id, "bo", "5", "cash")  // #2
	kitty.Void(cross(cur), id, pay, "typo")                        // #3
	kitty.RecordPayment(cross(cur), id, "bo", "5", "cash")         // #4

	testing.SetRealm(testing.NewUserRealm(bo))
	kitty.SetNickname(cross(cur), id, "bobo")

	testing.SetRealm(testing.NewUserRealm(ada))
	kitty.Close(cross(cur), id) // #5
	println(kitty.Audit(id))
}

// Output:
// ok

// Events:
// [
//   {
//     "type": "KittyCreated",
//     "attrs": [
//       {
//         "key": "id",
//         "value": "1"
//       },
//       {
//         "key": "creator",
//         "value": "g1v9jxzh6lta047h6lta047h6lta047h6l6e3au6"
//       },
//       {
//         "key": "name",
//         "value": "Weekend"
//       }
//     ],
//     "pkg_path": "gno.land/r/g14gtf8hpxvcle0nz7eeed43vv3ejzmu66lvqw0l/kitty"
//   },
//   {
//     "type": "MemberAdded",
//     "attrs": [
//       {
//         "key": "id",
//         "value": "1"
//       },
//       {
//         "key": "member",
//         "value": "g1v9jxzh6lta047h6lta047h6lta047h6l6e3au6"
//       },
//       {
//         "key": "nickname",
//         "value": "ada"
//       }
//     ],
//     "pkg_path": "gno.land/r/g14gtf8hpxvcle0nz7eeed43vv3ejzmu66lvqw0l/kitty"
//   },
//   {
//     "type": "MemberAdded",
//     "attrs": [
//       {
//         "key": "id",
//         "value": "1"
//       },
//       {
//         "key": "member",
//         "value": "g1vfh47h6lta047h6lta047h6lta047h6l6fvla6"
//       },
//       {
//         "key": "nickname",
//         "value": "bo"
//       }
//     ],
//     "pkg_path": "gno.land/r/g14gtf8hpxvcle0nz7eeed43vv3ejzmu66lvqw0l/kitty"
//   },
//   {
//     "type": "ExpenseAdded",
//     "attrs": [
//       {
//         "key": "id",
//         "value": "1"
//       },
//       {
//         "key": "event",
//         "value": "1"
//       },
//       {
//         "key": "payer",
//         "value": "g1v9jxzh6lta047h6lta047h6lta047h6l6e3au6"
//       },
//       {
//         "key": "amount",
//         "value": "10000000"
//       },
//       {
//         "key": "author",
//         "value": "g1v9jxzh6lta047h6lta047h6lta047h6l6e3au6"
//       }
//     ],
//     "pkg_path": "gno.land/r/g14gtf8hpxvcle0nz7eeed43vv3ejzmu66lvqw0l/kitty"
//   },
//   {
//     "type": "PaymentRecorded",
//     "attrs": [
//       {
//         "key": "id",
//         "value": "1"
//       },
//       {
//         "key": "from",
//         "value": "g1vfh47h6lta047h6lta047h6lta047h6l6fvla6"
//       },
//       {
//         "key": "to",
//         "value": "g1v9jxzh6lta047h6lta047h6lta047h6l6e3au6"
//       },
//       {
//         "key": "amount",
//         "value": "5000000"
//       },
//       {
//         "key": "rounded",
//         "value": "false"
//       },
//       {
//         "key": "event",
//         "value": "2"
//       }
//     ],
//     "pkg_path": "gno.land/r/g14gtf8hpxvcle0nz7eeed43vv3ejzmu66lvqw0l/kitty"
//   },
//   {
//     "type": "EventVoided",
//     "attrs": [
//       {
//         "key": "id",
//         "value": "1"
//       },
//       {
//         "key": "event",
//         "value": "3"
//       },
//       {
//         "key": "target",
//         "value": "2"
//       },
//       {
//         "key": "author",
//         "value": "g1v9jxzh6lta047h6lta047h6lta047h6l6e3au6"
//       },
//       {
//         "key": "kind",
//         "value": "payment"
//       },
//       {
//         "key": "amount",
//         "value": "5000000"
//       }
//     ],
//     "pkg_path": "gno.land/r/g14gtf8hpxvcle0nz7eeed43vv3ejzmu66lvqw0l/kitty"
//   },
//   {
//     "type": "PaymentRecorded",
//     "attrs": [
//       {
//         "key": "id",
//         "value": "1"
//       },
//       {
//         "key": "from",
//         "value": "g1vfh47h6lta047h6lta047h6lta047h6l6fvla6"
//       },
//       {
//         "key": "to",
//         "value": "g1v9jxzh6lta047h6lta047h6lta047h6l6e3au6"
//       },
//       {
//         "key": "amount",
//         "value": "5000000"
//       },
//       {
//         "key": "rounded",
//         "value": "false"
//       },
//       {
//         "key": "event",
//         "value": "4"
//       }
//     ],
//     "pkg_path": "gno.land/r/g14gtf8hpxvcle0nz7eeed43vv3ejzmu66lvqw0l/kitty"
//   },
//   {
//     "type": "NicknameChanged",
//     "attrs": [
//       {
//         "key": "id",
//         "value": "1"
//       },
//       {
//         "key": "member",
//         "value": "g1vfh47h6lta047h6lta047h6lta047h6l6fvla6"
//       },
//       {
//         "key": "nickname",
//         "value": "bobo"
//       }
//     ],
//     "pkg_path": "gno.land/r/g14gtf8hpxvcle0nz7eeed43vv3ejzmu66lvqw0l/kitty"
//   },
//   {
//     "type": "MemberConfirmed",
//     "attrs": [
//       {
//         "key": "id",
//         "value": "1"
//       },
//       {
//         "key": "member",
//         "value": "g1vfh47h6lta047h6lta047h6lta047h6l6fvla6"
//       }
//     ],
//     "pkg_path": "gno.land/r/g14gtf8hpxvcle0nz7eeed43vv3ejzmu66lvqw0l/kitty"
//   },
//   {
//     "type": "KittyClosed",
//     "attrs": [
//       {
//         "key": "id",
//         "value": "1"
//       },
//       {
//         "key": "event",
//         "value": "5"
//       }
//     ],
//     "pkg_path": "gno.land/r/g14gtf8hpxvcle0nz7eeed43vv3ejzmu66lvqw0l/kitty"
//   }
// ]
