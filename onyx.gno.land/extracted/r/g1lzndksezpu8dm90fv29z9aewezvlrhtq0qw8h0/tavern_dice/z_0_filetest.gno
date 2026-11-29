// PKGPATH: gno.land/r/deployer/main
package main

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	tavern_dice "gno.land/r/g1lzndksezpu8dm90fv29z9aewezvlrhtq0qw8h0/tavern_dice"
)

// Happy path: create -> accept -> roll -> roll -> settled.
// Prints only deterministic invariants (never the roll values or the
// winner, which depend on block height): the duel finishes, the realm
// keeps nothing, and the two players receive exactly the pot between them.
func main(cur realm) {
	alice := address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	bob := address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")
	realmAddr := chain.PackageAddress("gno.land/r/g1lzndksezpu8dm90fv29z9aewezvlrhtq0qw8h0/tavern_dice")
	stake := int64(1000000) // 1 GNOT

	mainAddr := chain.PackageAddress("gno.land/r/deployer/main")
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	testing.IssueCoins(mainAddr, chain.Coins{{Denom: "ugnot", Amount: 10000000}})

	// Alice creates duel #1 against Bob.
	banker_.SendCoins(mainAddr, realmAddr, chain.Coins{{"ugnot", stake}})
	testing.SetOriginSend(chain.Coins{{"ugnot", stake}})
	testing.SetRealm(testing.NewUserRealm(alice))
	id := tavern_dice.CreateDuel(cross(cur), bob, stake)
	if id != 1 {
		panic("expected duel id 1")
	}
	println("duel created: id=1")

	// Bob accepts with the same stake.
	banker_.SendCoins(mainAddr, realmAddr, chain.Coins{{"ugnot", stake}})
	testing.SetOriginSend(chain.Coins{{"ugnot", stake}})
	testing.SetRealm(testing.NewUserRealm(bob))
	tavern_dice.AcceptDuel(cross(cur), 1)
	println("duel accepted")

	// Both roll. Values are asserted in range, never printed.
	testing.SetRealm(testing.NewUserRealm(alice))
	r1 := tavern_dice.Roll(cross(cur), 1)
	if r1 < 1 || r1 > 6 {
		panic("alice roll out of range")
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	r2 := tavern_dice.Roll(cross(cur), 1)
	if r2 < 1 || r2 > 6 {
		panic("bob roll out of range")
	}
	println("rolls in range: true")

	// Duel must be finished, realm keeps nothing, players got the pot.
	detail := tavern_dice.Render("duel/1")
	if !strings.Contains(detail, "finished") {
		panic("duel did not finish after both rolls")
	}
	println("duel finished: true")
	println("realm balance after settle:", banker_.GetCoin(realmAddr, "ugnot"))
	received := banker_.GetCoin(alice, "ugnot") + banker_.GetCoin(bob, "ugnot")
	println("players received total:", received)
}

// Output:
// duel created: id=1
// duel accepted
// rolls in range: true
// duel finished: true
// realm balance after settle: 0
// players received total: 2000000
