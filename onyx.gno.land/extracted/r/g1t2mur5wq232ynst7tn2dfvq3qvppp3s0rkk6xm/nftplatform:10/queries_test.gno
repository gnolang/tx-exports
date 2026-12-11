package nftplatform

import (
	"testing"
)

func TestQueriesReflectState(cur realm, t *testing.T) {
	resetContract(cur, t)

	testing.SetRealm(testing.NewUserRealm(testAlice))
	mintAs(cur, t)
	testing.SetRealm(testing.NewUserRealm(testBob))
	mintAs(cur, t)

	if got := TotalSupply(); got != 2 {
		t.Fatalf("expected supply 2 got %d", got)
	}
	if MaxSupply() != maxSupply || MintPrice() != mintPrice {
		t.Fatalf("config getters mismatch")
	}
	if GetTokensByOwner(testAlice) != "1" {
		t.Fatalf("expected alice tokens '1' got %q", GetTokensByOwner(testAlice))
	}
	if GetTokenOwner(2) != testBob.String() {
		t.Fatalf("expected token 2 owner bob")
	}

	stats := GetMintStatsJSON()
	if !containsSubstring(stats, "\"totalSupply\":2") {
		t.Fatalf("mint stats missing supply: %s", stats)
	}
	if !containsSubstring(stats, "\"mintPrice\":7000000") {
		t.Fatalf("mint stats missing price: %s", stats)
	}

	collection := GetCollectionStatsJSON()
	if !containsSubstring(collection, "\"rarityPool\":") {
		t.Fatalf("collection stats missing rarity pool: %s", collection)
	}

	player := GetPlayerStateJSON(testAlice)
	if !containsSubstring(player, "\"ownedTokens\":[1]") {
		t.Fatalf("player state missing owned tokens: %s", player)
	}
}

func TestListingsJSONShape(cur realm, t *testing.T) {
	resetContract(cur, t)

	testing.SetRealm(testing.NewUserRealm(testAlice))
	mintAs(cur, t)
	testing.SetRealm(testing.NewUserRealm(testAlice))
	ListToken(cross(cur), 1, testListPrice)

	listings := GetAllListingsWithPricesJSON()
	if !containsSubstring(listings, "\"tokenID\":1") {
		t.Fatalf("listings missing token: %s", listings)
	}
	if !containsSubstring(listings, "\"price\":12000000") {
		t.Fatalf("listings missing price: %s", listings)
	}

	mine := GetMyListingsJSON(testAlice)
	if !containsSubstring(mine, "\"tokenID\":1") {
		t.Fatalf("my listings missing token: %s", mine)
	}
}
