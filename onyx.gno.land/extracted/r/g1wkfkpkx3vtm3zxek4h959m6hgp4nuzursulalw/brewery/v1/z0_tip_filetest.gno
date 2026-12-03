// PKGPATH: gno.land/r/test
package test

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"

	brewery "gno.land/r/g1wkfkpkx3vtm3zxek4h959m6hgp4nuzursulalw/brewery/v1"
)

var (
	alice   = testutils.TestAddress("alice")
	carol   = testutils.TestAddress("carol")
	brewery_ = chain.PackageAddress("gno.land/r/g1wkfkpkx3vtm3zxek4h959m6hgp4nuzursulalw/brewery/v1")
)

func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(alice))
	println(brewery.Brew(cross(cur), "k", "ceghin"))

	// Carol plays, then tips 2.5 GNOT. The coins sent with a call land on
	// the realm's address first; the test sends them there as the chain would.
	testing.SetRealm(testing.NewUserRealm(carol))
	println(brewery.Play(cross(cur), 1, "chicken neck"))

	tip := chain.Coins{{"ugnot", 2_500_000}}
	testing.IssueCoins(carol, tip)
	testing.SetOriginCaller(carol)
	testing.SetOriginSend(tip)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(carol, brewery_, tip)
	println("before:", balance(alice), balance(brewery_))

	testing.SetRealm(testing.NewUserRealm(carol))
	println(brewery.Tip(cross(cur), 1))
	println("after:", balance(alice), balance(brewery_))

	page := brewery.Render("brew/1")
	println(strings.Contains(page, "Tipped 2.5 GNOT so far, by 1 tip."))
	println(strings.Contains(brewery.Render(""), "| 1 | 2.5 GNOT |"))
}

func balance(a address) int64 {
	return banker.NewReadonlyBanker().GetCoins(a).AmountOf("ugnot")
}

// Output:
// Brewed #1: center K, 22 words, 2 pangrams, max score 95.
// +8 points for 2 words. Brew #1: 2 of 22 words, 8/95 points, Patron.
// before: 0 2500000
// Sent 2.5 GNOT to the brewer of #1.
// after: 2500000 0
// true
// true
