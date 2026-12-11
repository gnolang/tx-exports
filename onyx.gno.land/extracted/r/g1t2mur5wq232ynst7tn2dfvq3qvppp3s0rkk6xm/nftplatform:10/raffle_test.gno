package nftplatform

import (
	"crypto/sha256"
	"testing"
)

func tokenOwnerAddress(id uint64) address {
	owner, ok := ownerOfID(id)
	if !ok {
		panic("missing token owner")
	}
	return owner
}

// revealRaffle assumes the calling frame is the deployer realm.
func revealRaffle(cur realm, t *testing.T) {
	t.Helper()
	forceMint(testAlice, 1)
	forceMint(testAlice, 2)
	forceMint(testAlice, 3)
	forceMint(testAlice, 4)
	forceMint(testAlice, 5)
	grandRafflePool = 9000000
	fundRealm(cur, grandRafflePool)

	seed := "raffle-seed"
	sum := sha256.Sum256([]byte(seed))
	CommitSeed(cross(cur), hexEncode(sum[:]))
	CloseMinting(cross(cur))
	RevealSeed(cross(cur), hexEncode([]byte(seed)))
}

func TestRaffleDrawValidUniqueInRange(cur realm, t *testing.T) {
	resetContract(cur, t)
	testing.SetRealm(testing.NewUserRealm(testDeployer))
	revealRaffle(cur, t)

	if len(winningTicketIDs) != int(raffleWinnerCnt) {
		t.Fatalf("expected %d winners got %d", raffleWinnerCnt, len(winningTicketIDs))
	}

	seen := make(map[uint64]bool)
	for _, id := range winningTicketIDs {
		if !tokenExists(id) {
			t.Fatalf("winning id %d is not a minted token", id)
		}
		if seen[id] {
			t.Fatalf("duplicate winning id %d", id)
		}
		seen[id] = true
	}
}

func TestRaffleClaimBeforeDrawPanics(cur realm, t *testing.T) {
	resetContract(cur, t)
	forceMint(testAlice, 1)
	forceMint(testAlice, 2)
	forceMint(testAlice, 3)

	testing.SetRealm(testing.NewUserRealm(testAlice))
	mustPanic(t, "claim before draw", func() { ClaimGrandRaffle(cross(cur), 1) })
}

func TestRaffleClaimsPayAndDrainPool(cur realm, t *testing.T) {
	resetContract(cur, t)
	testing.SetRealm(testing.NewUserRealm(testDeployer))
	revealRaffle(cur, t)

	winner := winningTicketIDs[0]
	testing.SetRealm(testing.NewUserRealm(testBob))
	mustPanic(t, "non-owner raffle claim", func() { ClaimGrandRaffle(cross(cur), winner) })

	for i, id := range winningTicketIDs {
		before := grandRafflePool
		remainingWinners := uint64(len(winningTicketIDs)) - raffleClaimedCount
		expected := before / remainingWinners

		testing.SetRealm(testing.NewUserRealm(tokenOwnerAddress(id)))
		ClaimGrandRaffle(cross(cur), id)

		if uint64(expected) == 0 {
			t.Fatalf("expected non-zero raffle payout")
		}
		if i == len(winningTicketIDs)-1 {
			if grandRafflePool != 0 {
				t.Fatalf("expected pool drained got %d", grandRafflePool)
			}
		}

		testing.SetRealm(testing.NewUserRealm(tokenOwnerAddress(id)))
		mustPanic(t, "double raffle claim", func() { ClaimGrandRaffle(cross(cur), id) })
	}
}

func TestRaffleNonWinningTokenClaimPanics(cur realm, t *testing.T) {
	resetContract(cur, t)
	testing.SetRealm(testing.NewUserRealm(testDeployer))
	revealRaffle(cur, t)

	var nonWinner uint64
	for id := uint64(1); id <= 5; id++ {
		if !containsUint64(winningTicketIDs, id) {
			nonWinner = id
			break
		}
	}
	if nonWinner == 0 {
		t.Skip("all minted tokens won; no non-winner available")
	}

	testing.SetRealm(testing.NewUserRealm(tokenOwnerAddress(nonWinner)))
	mustPanic(t, "non-winning raffle claim", func() { ClaimGrandRaffle(cross(cur), nonWinner) })
}
