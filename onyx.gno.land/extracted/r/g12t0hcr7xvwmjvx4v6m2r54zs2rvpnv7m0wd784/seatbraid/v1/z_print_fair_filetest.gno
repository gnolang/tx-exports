// PKGPATH: gno.land/r/g12t0hcr7xvwmjvx4v6m2r54zs2rvpnv7m0wd784/seatbraid/v1/filetests/z_print_fair

package z_print_fair

import (
	"testing"

	seatbraid "gno.land/r/g12t0hcr7xvwmjvx4v6m2r54zs2rvpnv7m0wd784/seatbraid/v1"
)

const (
	hostAddr = address("g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm")
	adaAddr  = address("g1sp8v98h2gadm5jggtzz9w5ksexqn68ympsd68h")
	boAddr   = address("g1juz2yxmdsa6audkp6ep9vfv80c8p5u76e03vvh")
	cyAddr   = address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")

	roster = "g1sp8v98h2gadm5jggtzz9w5ksexqn68ympsd68h,Printmaking\n" +
		"g1juz2yxmdsa6audkp6ep9vfv80c8p5u76e03vvh,Ceramics\n" +
		"g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0,Bookbinding\n" +
		"g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c,Photography"
)

func main(cur realm) {
	testing.SetHeight(100)
	testing.SetRealm(testing.NewUserRealm(hostAddr))
	seatbraid.Create(cross(cur), "print-fair", "Print Fair", 130, roster)

	testing.SetRealm(testing.NewUserRealm(adaAddr))
	seatbraid.Rank(cross(cur), hostAddr, "print-fair", 0, "2,3")
	testing.SetRealm(testing.NewUserRealm(boAddr))
	seatbraid.Rank(cross(cur), hostAddr, "print-fair", 0, "3")
	testing.SetRealm(testing.NewUserRealm(cyAddr))
	seatbraid.Rank(cross(cur), hostAddr, "print-fair", 0, "1")

	testing.SetHeight(130)
	testing.SetRealm(testing.NewUserRealm(hostAddr))
	seatbraid.Settle(cross(cur), hostAddr, "print-fair")

	println(seatbraid.Render(":b/" + hostAddr.String() + "/print-fair"))
	println(seatbraid.Render(":b/" + hostAddr.String() + "/print-fair/receipt"))
}

// Output:
// # Print Fair
//
// `g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm/print-fair`
//
// - Phase: **settled**
// - Close height: 130
// - Current height: 130
// - Seats: 4
//
// **3 people moved. 1 kept their seat.**
//
// [Open the receipt](/r/g12t0hcr7xvwmjvx4v6m2r54zs2rvpnv7m0wd784/seatbraid/v1:b/g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm/print-fair/receipt)
//
// ## Seats
//
// | Seat | Holder | Label | Choices | Final | Round | Reason |
// |---|---|---|---|---|---|---|
// | 1 | g1sp8v98h2...d68h | Printmaking | #2 Ceramics, #3 Bookbinding | #2 Ceramics | 1 | moved |
// | 2 | g1juz2yxmd...3vvh | Ceramics | #3 Bookbinding | #3 Bookbinding | 1 | moved |
// | 3 | g1dmt3sa5u...3xc0 | Bookbinding | #1 Printmaking | #1 Printmaking | 1 | moved |
// | 4 | g1akeqsvhu...g37c | Photography | keeps seat | #4 Photography | 1 | kept seat |
//
// Seat IDs follow roster order. The organizer cannot change the roster after opening.
//
// # Receipt — Print Fair
//
// **3 people moved. 1 kept their seat.**
//
// `g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm/print-fair` · settled in 1 round(s)
//
// ## Cycles
//
// ### Round 1
//
// - #1 Printmaking → #2 Ceramics → #3 Bookbinding → #1 Printmaking
// - #4 Photography (kept)
//
// ## Door list
//
// | Seat | Holder | Label | Final | Round | Reason |
// |---|---|---|---|---|---|
// | 1 | g1sp8v98h2...d68h | Printmaking | #2 Ceramics | 1 | moved |
// | 2 | g1juz2yxmd...3vvh | Ceramics | #3 Bookbinding | 1 | moved |
// | 3 | g1dmt3sa5u...3xc0 | Bookbinding | #1 Printmaking | 1 | moved |
// | 4 | g1akeqsvhu...g37c | Photography | #4 Photography | 1 | kept seat |
//
// [Back to the exchange](/r/g12t0hcr7xvwmjvx4v6m2r54zs2rvpnv7m0wd784/seatbraid/v1:b/g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm/print-fair)

// Gas:
// 29668614

// Events:
// [
//   {
//     "type": "ExchangeOpened",
//     "attrs": [
//       {
//         "key": "host",
//         "value": "g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm"
//       },
//       {
//         "key": "slug",
//         "value": "print-fair"
//       },
//       {
//         "key": "close_height",
//         "value": "130"
//       },
//       {
//         "key": "count",
//         "value": "4"
//       }
//     ],
//     "pkg_path": "gno.land/r/g12t0hcr7xvwmjvx4v6m2r54zs2rvpnv7m0wd784/seatbraid/v1"
//   },
//   {
//     "type": "RankingChanged",
//     "attrs": [
//       {
//         "key": "host",
//         "value": "g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm"
//       },
//       {
//         "key": "slug",
//         "value": "print-fair"
//       },
//       {
//         "key": "seat",
//         "value": "1"
//       },
//       {
//         "key": "revision",
//         "value": "1"
//       }
//     ],
//     "pkg_path": "gno.land/r/g12t0hcr7xvwmjvx4v6m2r54zs2rvpnv7m0wd784/seatbraid/v1"
//   },
//   {
//     "type": "RankingChanged",
//     "attrs": [
//       {
//         "key": "host",
//         "value": "g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm"
//       },
//       {
//         "key": "slug",
//         "value": "print-fair"
//       },
//       {
//         "key": "seat",
//         "value": "2"
//       },
//       {
//         "key": "revision",
//         "value": "1"
//       }
//     ],
//     "pkg_path": "gno.land/r/g12t0hcr7xvwmjvx4v6m2r54zs2rvpnv7m0wd784/seatbraid/v1"
//   },
//   {
//     "type": "RankingChanged",
//     "attrs": [
//       {
//         "key": "host",
//         "value": "g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm"
//       },
//       {
//         "key": "slug",
//         "value": "print-fair"
//       },
//       {
//         "key": "seat",
//         "value": "3"
//       },
//       {
//         "key": "revision",
//         "value": "1"
//       }
//     ],
//     "pkg_path": "gno.land/r/g12t0hcr7xvwmjvx4v6m2r54zs2rvpnv7m0wd784/seatbraid/v1"
//   },
//   {
//     "type": "ExchangeSettled",
//     "attrs": [
//       {
//         "key": "host",
//         "value": "g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm"
//       },
//       {
//         "key": "slug",
//         "value": "print-fair"
//       },
//       {
//         "key": "moved",
//         "value": "3"
//       },
//       {
//         "key": "rounds",
//         "value": "1"
//       }
//     ],
//     "pkg_path": "gno.land/r/g12t0hcr7xvwmjvx4v6m2r54zs2rvpnv7m0wd784/seatbraid/v1"
//   }
// ]
