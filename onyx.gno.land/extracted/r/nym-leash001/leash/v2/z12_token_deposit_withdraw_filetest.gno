// PKGPATH: gno.land/r/nym-leash001/test

package test

import (
	"chain"
	"testing"

	"gno.land/p/nt/testutils/v0"
	leash "gno.land/r/nym-leash001/leash/v2"
	"gno.land/r/nym-leash001/lshusd"
)

func main(cur realm) {
	alice := testutils.TestAddress("alice")
	vault := chain.PackageAddress("gno.land/r/nym-leash001/leash/v2")
	testing.SetRealm(testing.NewUserRealm(alice))
	lshusd.Faucet(cross(cur))
	lshusd.Approve(cross(cur), vault, 400_000_000)
	leash.DepositToken(cross(cur), lshusd.Key, 400_000_000)
	println(leash.GetBalance(alice, lshusd.Key), lshusd.BalanceOf(vault), lshusd.BalanceOf(alice))
	leash.WithdrawToken(cross(cur), lshusd.Key, 150_000_000)
	println(leash.GetBalance(alice, lshusd.Key), lshusd.BalanceOf(vault), lshusd.BalanceOf(alice))
}

// Output:
// 400000000 400000000 600000000
// 250000000 250000000 750000000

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
//         "value": "g1tmzs8crndqeaedle67tmr929z9ze2u25d2t9vu"
//       },
//       {
//         "key": "value",
//         "value": "400000000"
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
//         "value": "g1tmzs8crndqeaedle67tmr929z9ze2u25d2t9vu"
//       },
//       {
//         "key": "value",
//         "value": "400000000"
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
//         "value": "400000000"
//       }
//     ],
//     "pkg_path": "gno.land/r/nym-leash001/leash/v2"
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
//         "value": "g1tmzs8crndqeaedle67tmr929z9ze2u25d2t9vu"
//       },
//       {
//         "key": "to",
//         "value": "g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh"
//       },
//       {
//         "key": "value",
//         "value": "150000000"
//       }
//     ],
//     "pkg_path": "gno.land/p/nt/grc20/v0"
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
//         "value": "gno.land/r/nym-leash001/lshusd.lshUSD"
//       },
//       {
//         "key": "amount",
//         "value": "150000000"
//       }
//     ],
//     "pkg_path": "gno.land/r/nym-leash001/leash/v2"
//   }
// ]
