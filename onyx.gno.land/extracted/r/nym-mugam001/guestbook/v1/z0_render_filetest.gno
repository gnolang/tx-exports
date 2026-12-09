// Does not cover paging, not-found pages or every escape (render_test.gno); it pins one whole page and the events of signing, sweeping and withdrawing.

// PKGPATH: gno.land/r/test/guestbookdemo
package guestbookdemo

import (
	"chain"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/nym-mugam001/guestbook/v1"
)

func main(cur realm) {
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	book := chain.PackageAddress("gno.land/r/nym-mugam001/guestbook/v1")

	testing.SetRealm(testing.NewUserRealm(alice))
	guestbook.Sign(cross(cur), "gm from alice")

	testing.SetRealm(testing.NewUserRealm(bob))
	testing.IssueCoins(book, chain.Coins{{"ugnot", 1500000}})
	testing.SetOriginSend(chain.Coins{{"ugnot", 1500000}})
	guestbook.Sign(cross(cur), "Thanks! Here is **1.5 GNOT** and a [link](https://e.x)")

	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/guestbookdemo"))
	testing.SetOriginSend(chain.Coins{})
	guestbook.Sign(cross(cur), "signed by a realm, so no tip")

	println(guestbook.Render(""))

	testing.SetRealm(testing.NewUserRealm(guestbook.Owner()))
	// 250 ugnot arrive by a plain bank send, outside any Sign call.
	testing.IssueCoins(book, chain.Coins{{"ugnot", 250}})
	println(guestbook.Sweep(cross(cur)))
	println(guestbook.TotalTips())
	println(guestbook.Withdraw(cross(cur)))
	println(guestbook.TotalTips())
}

// Output:
// # Guestbook
//
// Anyone can sign with a message of up to 280 characters. Send GNOT with your Sign call to tip the owner; tips wait here until the owner withdraws them.
//
// **3 entries** and **1.5 GNOT** in tips waiting for the owner.
//
// ## Sign
//
// <gno-form exec="Sign">
// <gno-input name="message" placeholder="Your message" description="1 to 280 characters, on one line. This form signs without a tip." required="true" />
// </gno-form>
//
// ## Entries
//
// - **3.** [g1r69r5hwu5cv3yj7nnxa5cuen9kp6z4me5pv3nj](/u/g1r69r5hwu5cv3yj7nnxa5cuen9kp6z4me5pv3nj) at block 123: signed by a realm\, so no tip
// - **2.** [g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu](/u/g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu) at block 123, tip 1.5 GNOT: Thanks\! Here is \*\*1\.5 GNOT\*\* and a \[link\]\(https\:\/\/e\.x\)
// - **1.** [g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh](/u/g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh) at block 123: gm from alice
//
// 250
// 1500000
// 1500000
// 0

// Events:
// [
//   {
//     "type": "Signed",
//     "attrs": [
//       {
//         "key": "id",
//         "value": "1"
//       },
//       {
//         "key": "author",
//         "value": "g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh"
//       },
//       {
//         "key": "tip",
//         "value": "0"
//       }
//     ],
//     "pkg_path": "gno.land/r/nym-mugam001/guestbook/v1"
//   },
//   {
//     "type": "Signed",
//     "attrs": [
//       {
//         "key": "id",
//         "value": "2"
//       },
//       {
//         "key": "author",
//         "value": "g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu"
//       },
//       {
//         "key": "tip",
//         "value": "1500000"
//       }
//     ],
//     "pkg_path": "gno.land/r/nym-mugam001/guestbook/v1"
//   },
//   {
//     "type": "Signed",
//     "attrs": [
//       {
//         "key": "id",
//         "value": "3"
//       },
//       {
//         "key": "author",
//         "value": "g1r69r5hwu5cv3yj7nnxa5cuen9kp6z4me5pv3nj"
//       },
//       {
//         "key": "tip",
//         "value": "0"
//       }
//     ],
//     "pkg_path": "gno.land/r/nym-mugam001/guestbook/v1"
//   },
//   {
//     "type": "Swept",
//     "attrs": [
//       {
//         "key": "amount",
//         "value": "250"
//       },
//       {
//         "key": "recipient",
//         "value": "g1ruyz9ujtdpjlcdzxyscfnc6jqr04mzv8jzu8da"
//       }
//     ],
//     "pkg_path": "gno.land/r/nym-mugam001/guestbook/v1"
//   },
//   {
//     "type": "Withdrawn",
//     "attrs": [
//       {
//         "key": "amount",
//         "value": "1500000"
//       },
//       {
//         "key": "recipient",
//         "value": "g1ruyz9ujtdpjlcdzxyscfnc6jqr04mzv8jzu8da"
//       }
//     ],
//     "pkg_path": "gno.land/r/nym-mugam001/guestbook/v1"
//   }
// ]
