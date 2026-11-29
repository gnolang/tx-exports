// PKGPATH: gno.land/r/test
package test

import (
	"chain"
	"chain/banker"
	"fmt"
	"testing"

	"gno.land/p/nt/testutils/v0"
	arena "gno.land/r/arena3"
)

var (
	alice     = testutils.TestAddress("alice")
	bob       = testutils.TestAddress("bob")
	realmAddr = chain.PackageAddress("gno.land/r/arena3")
	readonly  = banker.NewReadonlyBanker()
)

func main(cur realm) {
	testing.SetHeight(1000)
	testing.IssueCoins(alice, chain.Coins{{"ugnot", 100_000_000}})
	testing.IssueCoins(bob, chain.Coins{{"ugnot", 100_000_000}})

	// Alice registers through a real tx-origin call.
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(chain.Coins{})
	arena.Register(cross(cur))
	fmt.Println("alice level:", arena.GetPlayer(alice).Level)
	fmt.Println("alice cards:", len(arena.GetCards(alice)))

	// Deck of the 5 starters.
	cards := arena.GetCards(alice)
	var deck [5]int
	for i, c := range cards {
		deck[i] = c.InstanceID
	}
	arena.SetDeck(cross(cur), deck[0], deck[1], deck[2], deck[3], deck[4])
	fmt.Println("alice deck set:", arena.GetPlayer(alice).DeckSet)

	// Buy a rare, upgrade it once, unlock its skill, all paid.
	testing.SetOriginSend(chain.Coins{{"ugnot", 5_000_000}})
	arena.BuyCard(cross(cur), 4)
	fmt.Println("alice cards after buy:", len(arena.GetCards(alice)))
	bought := arena.GetCards(alice)[5].InstanceID
	testing.SetOriginSend(chain.Coins{{"ugnot", 1_000_000}})
	arena.UpgradeCard(cross(cur), bought)
	testing.SetOriginSend(chain.Coins{{"ugnot", 3_000_000}})
	arena.UnlockSkill(cross(cur), bought)
	fmt.Println("bought card level:", arena.GetCards(alice)[5].Level)
	fmt.Println("bought card skill:", arena.GetCards(alice)[5].Skill)

	// Lock 10 GNOT at height 1000, unlock at height 1700.
	testing.SetOriginSend(chain.Coins{{"ugnot", 10_000_000}})
	arena.LockGNOT(cross(cur), 10_000_000)
	testing.IssueCoins(realmAddr, chain.Coins{{"ugnot", 10_000_000}})
	fmt.Println("alice locked:", arena.GetPlayer(alice).Locked)
	fmt.Println("alice unlock height:", arena.GetPlayer(alice).UnlockHeight)
	testing.SetHeight(1700)
	testing.SetOriginSend(chain.Coins{})
	arena.UnlockGNOT(cross(cur))
	fmt.Println("alice locked after unlock:", arena.GetPlayer(alice).Locked)
	fmt.Println("alice balance after unlock:", readonly.GetCoin(alice, "ugnot"))
	fmt.Println("realm balance after unlock:", readonly.GetCoin(realmAddr, "ugnot"))

	// A full battle, attack only, to a result.
	testing.SetHeight(2000)
	arena.StartBattle(cross(cur), 2)
	turns := 0
	for arena.GetBattle(alice).Status == "active" && turns < 300 {
		arena.BattleAction(cross(cur), 1)
		turns++
	}
	fmt.Println("battle status:", arena.GetBattle(alice).Status)
	fmt.Println("battle turns:", turns)
	fmt.Println("alice wins:", arena.GetPlayer(alice).Wins)
	fmt.Println("alice losses:", arena.GetPlayer(alice).Losses)
	fmt.Println("alice xp:", arena.GetPlayer(alice).XP)
	fmt.Println("render player:", arena.Render(alice.String()))
}

// Output:
// alice level: 1
// alice cards: 5
// alice deck set: true
// alice cards after buy: 6
// bought card level: 2
// bought card skill: true
// alice locked: 10000000
// alice unlock height: 1700
// alice locked after unlock: 0
// alice balance after unlock: 110000000
// realm balance after unlock: 0
// battle status: won
// battle turns: 58
// alice wins: 1
// alice losses: 0
// alice xp: 40
// render player: PLAYER g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh
// LEVEL 1
// XP 40
// WINS 1
// LOSSES 0
// LOCKED 0
// LOCK_UNTIL 0
//
