package nftplatform

import (
	"testing"
)

func TestMintSequentialIDsAndFeeSplit(cur realm, t *testing.T) {
	resetContract(cur, t)

	testing.SetRealm(testing.NewUserRealm(testAlice))
	id1 := mintAs(cur, t)
	testing.SetRealm(testing.NewUserRealm(testBob))
	id2 := mintAs(cur, t)
	if id1 != 1 || id2 != 2 {
		t.Fatalf("expected sequential ids 1,2 got %d,%d", id1, id2)
	}

	if got := TotalSupply(); got != 2 {
		t.Fatalf("expected supply 2 got %d", got)
	}

	expectedInstant := (mintPrice * instantPct / 100) * 2
	expectedRarity := (mintPrice * rarityPct / 100) * 2
	expectedGrand := (mintPrice * grandPct / 100) * 2
	if instantPool != expectedInstant {
		t.Fatalf("instant pool: expected %d got %d", expectedInstant, instantPool)
	}
	if rarityPool != expectedRarity {
		t.Fatalf("rarity pool: expected %d got %d", expectedRarity, rarityPool)
	}
	if grandRafflePool != expectedGrand {
		t.Fatalf("grand pool: expected %d got %d", expectedGrand, grandRafflePool)
	}

	expectedTreasury := (mintPrice * treasuryPct / 100) * 2
	if got := ugnotBalanceOf(cur, testDeployer); got != int64(expectedTreasury) {
		t.Fatalf("treasury balance: expected %d got %d", expectedTreasury, got)
	}
}

func TestMintRequiresExactPayment(cur realm, t *testing.T) {
	resetContract(cur, t)

	testing.SetRealm(testing.NewUserRealm(testAlice))
	payUgnot(mintPrice - 1)
	mustPanic(t, "underpayment", func() { Mint(cross(cur)) })

	testing.SetRealm(testing.NewUserRealm(testAlice))
	payUgnot(mintPrice + 1)
	mustPanic(t, "overpayment", func() { Mint(cross(cur)) })

	if TotalSupply() != 0 {
		t.Fatalf("expected no tokens minted, got %d", TotalSupply())
	}
}

func TestMintWalletLimit(cur realm, t *testing.T) {
	resetContract(cur, t)

	for i := uint64(0); i < maxPerWallet; i++ {
		testing.SetRealm(testing.NewUserRealm(testAlice))
		mintAs(cur, t)
	}
	if WalletMintCount(testAlice) != maxPerWallet {
		t.Fatalf("expected mint count %d got %d", maxPerWallet, WalletMintCount(testAlice))
	}

	testing.SetRealm(testing.NewUserRealm(testAlice))
	payUgnot(mintPrice)
	fundRealm(cur, mintPrice)
	mustPanic(t, "wallet limit", func() { Mint(cross(cur)) })
}

func TestMintStopsWhenClosed(cur realm, t *testing.T) {
	resetContract(cur, t)

	testing.SetRealm(testing.NewUserRealm(testAlice))
	mintAs(cur, t)

	testing.SetRealm(testing.NewUserRealm(testDeployer))
	CloseMinting(cross(cur))

	testing.SetRealm(testing.NewUserRealm(testBob))
	payUgnot(mintPrice)
	fundRealm(cur, mintPrice)
	mustPanic(t, "closed minting", func() { Mint(cross(cur)) })
}

func TestMintRecordsOwnershipIndex(cur realm, t *testing.T) {
	resetContract(cur, t)

	testing.SetRealm(testing.NewUserRealm(testAlice))
	id := mintAs(cur, t)
	if !hasWalletToken(testAlice, id) {
		t.Fatalf("minted token not indexed for owner")
	}
	if GetTokensByOwner(testAlice) != "1" {
		t.Fatalf("expected owner tokens '1' got %q", GetTokensByOwner(testAlice))
	}
}
