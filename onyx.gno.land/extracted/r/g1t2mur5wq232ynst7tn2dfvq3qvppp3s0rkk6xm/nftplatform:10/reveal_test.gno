package nftplatform

import (
	"crypto/sha256"
	"testing"
)

// commitSeedForTest assumes the calling frame is already the deployer realm.
func commitSeedForTest(cur realm, seed string) {
	sum := sha256.Sum256([]byte(seed))
	CommitSeed(cross(cur), hexEncode(sum[:]))
}

func TestCommitSeedOnceAndDeployerOnly(cur realm, t *testing.T) {
	resetContract(cur, t)

	seed := "reveal-test-seed"
	sum := sha256.Sum256([]byte(seed))
	hashHex := hexEncode(sum[:])

	testing.SetRealm(testing.NewUserRealm(testAlice))
	mustPanic(t, "non-deployer commit", func() { CommitSeed(cross(cur), hashHex) })

	testing.SetRealm(testing.NewUserRealm(testDeployer))
	commitSeedForTest(cur, seed)
	if CommittedHash() != hashHex {
		t.Fatalf("committed hash mismatch")
	}

	testing.SetRealm(testing.NewUserRealm(testDeployer))
	mustPanic(t, "double commit", func() { CommitSeed(cross(cur), hashHex) })
}

func TestRevealRequiresClosedMinting(cur realm, t *testing.T) {
	resetContract(cur, t)

	testing.SetRealm(testing.NewUserRealm(testDeployer))
	commitSeedForTest(cur, "seed")

	testing.SetRealm(testing.NewUserRealm(testAlice))
	mintAs(cur, t)

	testing.SetRealm(testing.NewUserRealm(testDeployer))
	mustPanic(t, "reveal before close", func() { RevealSeed(cross(cur), hexEncode([]byte("seed"))) })
}

func TestRevealRejectsWrongSeed(cur realm, t *testing.T) {
	resetContract(cur, t)

	testing.SetRealm(testing.NewUserRealm(testDeployer))
	commitSeedForTest(cur, "correct-seed")

	testing.SetRealm(testing.NewUserRealm(testAlice))
	mintAs(cur, t)
	testing.SetRealm(testing.NewUserRealm(testBob))
	mintAs(cur, t)
	testing.SetRealm(testing.NewUserRealm(testCarol))
	mintAs(cur, t)

	testing.SetRealm(testing.NewUserRealm(testDeployer))
	CloseMinting(cross(cur))

	testing.SetRealm(testing.NewUserRealm(testDeployer))
	mustPanic(t, "wrong seed", func() { RevealSeed(cross(cur), hexEncode([]byte("wrong-seed"))) })
	if IsRevealed() {
		t.Fatalf("contract revealed with wrong seed")
	}
}

func TestRevealDerivesTraitsAndRaffle(cur realm, t *testing.T) {
	resetContract(cur, t)

	testing.SetRealm(testing.NewUserRealm(testDeployer))
	commitSeedForTest(cur, "deterministic-seed")

	testing.SetRealm(testing.NewUserRealm(testAlice))
	mintAs(cur, t)
	testing.SetRealm(testing.NewUserRealm(testBob))
	mintAs(cur, t)
	testing.SetRealm(testing.NewUserRealm(testCarol))
	mintAs(cur, t)

	if GetTokenTraits(1) != "" {
		t.Fatalf("traits should be empty before reveal")
	}
	if GetTokenRarity(1) != "" {
		t.Fatalf("rarity should be empty before reveal")
	}

	testing.SetRealm(testing.NewUserRealm(testDeployer))
	CloseMinting(cross(cur))
	testing.SetRealm(testing.NewUserRealm(testDeployer))
	RevealSeed(cross(cur), hexEncode([]byte("deterministic-seed")))

	if !IsRevealed() {
		t.Fatalf("expected revealed")
	}
	if GetTokenTraits(1) == "" {
		t.Fatalf("expected a trait after reveal")
	}
	if GetTokenRarity(1) == "" {
		t.Fatalf("expected a rarity after reveal")
	}
	if !RaffleDrawn() {
		t.Fatalf("expected raffle drawn during reveal")
	}
	if len(winningTicketIDs) != int(raffleWinnerCnt) {
		t.Fatalf("expected %d winning ids got %d", raffleWinnerCnt, len(winningTicketIDs))
	}

	testing.SetRealm(testing.NewUserRealm(testDeployer))
	mustPanic(t, "double reveal", func() { RevealSeed(cross(cur), hexEncode([]byte("deterministic-seed"))) })
}

func TestTraitsAreDeterministic(cur realm, t *testing.T) {
	resetContract(cur, t)

	testing.SetRealm(testing.NewUserRealm(testDeployer))
	commitSeedForTest(cur, "same-seed")
	testing.SetRealm(testing.NewUserRealm(testAlice))
	mintAs(cur, t)
	testing.SetRealm(testing.NewUserRealm(testBob))
	mintAs(cur, t)
	testing.SetRealm(testing.NewUserRealm(testCarol))
	mintAs(cur, t)

	testing.SetRealm(testing.NewUserRealm(testDeployer))
	CloseMinting(cross(cur))
	testing.SetRealm(testing.NewUserRealm(testDeployer))
	RevealSeed(cross(cur), hexEncode([]byte("same-seed")))

	first := GetTokenTraits(2)
	second := GetTokenTraits(2)
	if first != second {
		t.Fatalf("trait not deterministic: %q vs %q", first, second)
	}
}
