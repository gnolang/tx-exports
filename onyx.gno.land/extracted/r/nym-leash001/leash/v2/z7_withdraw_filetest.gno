// PKGPATH: gno.land/r/nym-leash001/test

package test

import (
	"chain"
	"chain/banker"
	"testing"

	"gno.land/p/nt/testutils/v0"
	leash "gno.land/r/nym-leash001/leash/v2"
)

func main(cur realm) {
	alice := testutils.TestAddress("alice")
	vault := chain.PackageAddress("gno.land/r/nym-leash001/leash/v2")
	testing.IssueCoins(vault, chain.Coins{{"ugnot", 500}})
	testing.SetOriginSend(chain.Coins{{"ugnot", 500}})
	testing.SetRealm(testing.NewUserRealm(alice))
	leash.Deposit(cross(cur))
	bank := banker.NewReadonlyBanker()

	leash.Withdraw(cross(cur), 200)
	println(leash.GetBalance(alice, "ugnot"), bank.GetCoins(alice), bank.GetCoins(vault))
	leash.Withdraw(cross(cur), 300)
	println(leash.GetBalance(alice, "ugnot"), bank.GetCoins(alice), bank.GetCoins(vault))
}

// Output:
// 300 200ugnot 300ugnot
// 0 500ugnot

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
//         "value": "500"
//       }
//     ],
//     "pkg_path": "gno.land/r/nym-leash001/leash/v2"
//   },
//   {
//     "type": "Withdrawn",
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
//         "value": "200"
//       }
//     ],
//     "pkg_path": "gno.land/r/nym-leash001/leash/v2"
//   },
//   {
//     "type": "Withdrawn",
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
//         "value": "300"
//       }
//     ],
//     "pkg_path": "gno.land/r/nym-leash001/leash/v2"
//   }
// ]
