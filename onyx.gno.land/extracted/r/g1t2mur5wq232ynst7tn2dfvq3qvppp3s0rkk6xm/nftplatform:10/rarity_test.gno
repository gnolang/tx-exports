package nftplatform

import (
	"testing"
)

// forceMint bypasses the wallet limit so tests can create specific token IDs.
func forceMint(owner address, id uint64) {
	if err := ledger.Mint(owner, grcTokenID(id)); err != nil {
		panic(err)
	}
	registerMintedToken(owner, id)
}

func giveGoldenSetTo(owner address) {
	forceMint(owner, 7)
	forceMint(owner, 42)
	forceMint(owner, 88)
}

func TestGoldenSetClaim(cur realm, t *testing.T) {
	resetContract(cur, t)
	giveGoldenSetTo(testAlice)

	rarityPool = 9000000
	fundRealm(cur, rarityPool)

	testing.SetRealm(testing.NewUserRealm(testBob))
	mustPanic(t, "non-owner golden claim", func() { ClaimSetPrize(cross(cur)) })

	before := ugnotBalanceOf(cur, testAlice)
	testing.SetRealm(testing.NewUserRealm(testAlice))
	ClaimSetPrize(cross(cur))

	if rarityPool != 0 {
		t.Fatalf("expected rarity pool zero got %d", rarityPool)
	}
	if !goldenSetClaimed {
		t.Fatalf("expected set claimed flag")
	}
	after := ugnotBalanceOf(cur, testAlice)
	if after-before != 9000000 {
		t.Fatalf("expected payout 9000000 got %d", after-before)
	}

	testing.SetRealm(testing.NewUserRealm(testAlice))
	mustPanic(t, "double golden claim", func() { ClaimSetPrize(cross(cur)) })
}

func TestGoldenSetRequiresAllThree(cur realm, t *testing.T) {
	resetContract(cur, t)
	forceMint(testAlice, 7)
	forceMint(testAlice, 42)
	rarityPool = 9000000
	fundRealm(cur, rarityPool)

	testing.SetRealm(testing.NewUserRealm(testAlice))
	mustPanic(t, "missing golden token", func() { ClaimSetPrize(cross(cur)) })
}

func TestGoldenSetStatusJSON(cur realm, t *testing.T) {
	resetContract(cur, t)
	giveGoldenSetTo(testAlice)

	status := GetGoldenTicketStatusJSON(testAlice)
	if !containsSubstring(status, "\"complete\":true") {
		t.Fatalf("expected complete golden set, got %s", status)
	}
	if !containsSubstring(GetGoldenTicketStatusJSON(testBob), "\"complete\":false") {
		t.Fatalf("expected incomplete set for bob")
	}
}

func containsSubstring(haystack, needle string) bool {
	if len(needle) == 0 {
		return true
	}
	for i := 0; i+len(needle) <= len(haystack); i++ {
		if haystack[i:i+len(needle)] == needle {
			return true
		}
	}
	return false
}
