// PKGPATH: gno.land/r/deployer/main
package main

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	tavern_dice "gno.land/r/g1lzndksezpu8dm90fv29z9aewezvlrhtq0qw8h0/tavern_dice"
)

// Cancel + expiry paths: a challenger can cancel an open duel for a full
// refund, and anyone can refund an expired duel (open or active) so funds
// never lock. Prints only deterministic invariants.
func main(cur realm) {
	alice := address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	bob := address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")
	realmAddr := chain.PackageAddress("gno.land/r/g1lzndksezpu8dm90fv29z9aewezvlrhtq0qw8h0/tavern_dice")
	stake := int64(1000000) // 1 GNOT

	mainAddr := chain.PackageAddress("gno.land/r/deployer/main")
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	testing.IssueCoins(mainAddr, chain.Coins{{Denom: "ugnot", Amount: 10000000}})

	// Duel #1: create then cancel before anyone accepts.
	banker_.SendCoins(mainAddr, realmAddr, chain.Coins{{"ugnot", stake}})
	testing.SetOriginSend(chain.Coins{{"ugnot", stake}})
	testing.SetRealm(testing.NewUserRealm(alice))
	tavern_dice.CreateDuel(cross(cur), bob, stake)
	testing.SetRealm(testing.NewUserRealm(alice))
	tavern_dice.CancelDuel(cross(cur), 1)
	if !strings.Contains(tavern_dice.Render("duel/1"), "cancelled") {
		panic("duel 1 was not cancelled")
	}
	println("cancel ok: true")
	println("realm balance after cancel:", banker_.GetCoin(realmAddr, "ugnot"))

	// Duel #2: create + accept, then let it expire and refund.
	banker_.SendCoins(mainAddr, realmAddr, chain.Coins{{"ugnot", stake}})
	testing.SetOriginSend(chain.Coins{{"ugnot", stake}})
	testing.SetRealm(testing.NewUserRealm(alice))
	tavern_dice.CreateDuel(cross(cur), bob, stake)
	banker_.SendCoins(mainAddr, realmAddr, chain.Coins{{"ugnot", stake}})
	testing.SetOriginSend(chain.Coins{{"ugnot", stake}})
	testing.SetRealm(testing.NewUserRealm(bob))
	tavern_dice.AcceptDuel(cross(cur), 2)
	testing.SkipHeights(20000)
	// Anyone (here: alice) may trigger the expired refund.
	testing.SetRealm(testing.NewUserRealm(alice))
	tavern_dice.RefundExpired(cross(cur), 2)
	if !strings.Contains(tavern_dice.Render("duel/2"), "expired") {
		panic("duel 2 was not marked expired")
	}
	println("expired refund ok: true")
	println("realm balance after expiry refund:", banker_.GetCoin(realmAddr, "ugnot"))
	println("challenger total received:", banker_.GetCoin(alice, "ugnot"))
	println("opponent total received:", banker_.GetCoin(bob, "ugnot"))
}

// Output:
// cancel ok: true
// realm balance after cancel: 0
// expired refund ok: true
// realm balance after expiry refund: 0
// challenger total received: 2000000
// opponent total received: 1000000
