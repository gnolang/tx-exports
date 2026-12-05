// PKGPATH: gno.land/r/nym-tavernwall001/tavernwall/main

package main

import (
	"chain"
	"chain/banker"
	"testing"

	"gno.land/r/nym-tavernwall001/tavernwall"
)

func main(cur realm) {
	alice := address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	bob := address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")
	wallAddr := chain.PackageAddress("gno.land/r/nym-tavernwall001/tavernwall")

	// Alice pins a note.
	testing.SetRealm(testing.NewUserRealm(alice))
	tavernwall.PostNote(cross(cur), "first round is on me")
	println("notes after post:", tavernwall.NoteCount())

	// Bob tips alice 2 GNOT. The envelope (OriginSend) carries the
	// coins; IssueCoins simulates them landing at the realm address.
	testing.IssueCoins(wallAddr, chain.Coins{{Denom: "ugnot", Amount: 2000000}})
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 2000000}})
	amt := tavernwall.Tip(cross(cur), alice)
	println("tipped:", amt)

	ro := banker.NewReadonlyBanker()
	println("alice balance:", ro.GetCoin(alice, "ugnot"))
	println("wall balance:", ro.GetCoin(wallAddr, "ugnot"))

	tips, tipped := tavernwall.Totals()
	println("total tips:", tips)
	println("total tipped:", tipped)
	println(tavernwall.Render("top"))
}

// Output:
// notes after post: 1
// tipped: 2000000
// alice balance: 2000000
// wall balance: 0
// total tips: 1
// total tipped: 2000000
// ## 🏆 Top tippers
//
// 1. g1akeqsvh…ng37c — 2 GNOT
