package nftplatform

import (
	"crypto/sha256"
	"strconv"
	"testing"
)

func hash8Test(data []byte) uint64 {
	h := sha256.Sum256(data)
	var v uint64
	for i := 0; i < 8; i++ {
		v = v<<8 | uint64(h[i])
	}
	return v
}

// findSeedWinsToken1 finds a seed where token #1 is an instant win and #2 is not.
func findSeedWinsToken1() string {
	for i := 0; i < 100000; i++ {
		seed := "instant-seed-" + strconv.Itoa(i)
		if hash8Test([]byte(seed+":1:instantwin"))%instantWinModulus != 0 {
			continue
		}
		if hash8Test([]byte(seed+":2:instantwin"))%instantWinModulus == 0 {
			continue
		}
		return seed
	}
	panic("could not find suitable instant-win seed")
}

// revealWithSeed assumes the calling frame is the deployer realm.
func revealWithSeed(cur realm, t *testing.T, seed string) {
	t.Helper()
	sum := sha256.Sum256([]byte(seed))
	CommitSeed(cross(cur), hexEncode(sum[:]))
	CloseMinting(cross(cur))
	RevealSeed(cross(cur), hexEncode([]byte(seed)))
}

func TestInstantWinClaim(cur realm, t *testing.T) {
	resetContract(cur, t)

	seed := findSeedWinsToken1()
	testing.SetRealm(testing.NewUserRealm(testAlice))
	mintAs(cur, t)
	mintAs(cur, t)
	mintAs(cur, t)

	testing.SetRealm(testing.NewUserRealm(testDeployer))
	revealWithSeed(cur, t, seed)

	if !GetIsInstantWin(1) {
		t.Fatalf("token 1 should be an instant win for seed %q", seed)
	}
	if GetIsInstantWin(2) {
		t.Fatalf("token 2 should not be an instant win for seed %q", seed)
	}

	testing.SetRealm(testing.NewUserRealm(testBob))
	mustPanic(t, "non-owner claim", func() { ClaimInstantWin(cross(cur), 1) })

	testing.SetRealm(testing.NewUserRealm(testAlice))
	mustPanic(t, "non-winner claim", func() { ClaimInstantWin(cross(cur), 2) })

	before := instantPool
	testing.SetRealm(testing.NewUserRealm(testAlice))
	ClaimInstantWin(cross(cur), 1)
	if instantPool != before-instantPrize {
		t.Fatalf("pool: expected %d got %d", before-instantPrize, instantPool)
	}

	testing.SetRealm(testing.NewUserRealm(testAlice))
	mustPanic(t, "double claim", func() { ClaimInstantWin(cross(cur), 1) })
}

func TestInstantWinUnderfunded(cur realm, t *testing.T) {
	resetContract(cur, t)

	seed := findSeedWinsToken1()
	testing.SetRealm(testing.NewUserRealm(testAlice))
	mintAs(cur, t)
	mintAs(cur, t)
	mintAs(cur, t)

	testing.SetRealm(testing.NewUserRealm(testDeployer))
	revealWithSeed(cur, t, seed)

	instantPool = instantPrize - 1

	testing.SetRealm(testing.NewUserRealm(testAlice))
	mustPanic(t, "underfunded pool", func() { ClaimInstantWin(cross(cur), 1) })
	if claimedInstantWins[1] {
		t.Fatalf("claim should not be marked when pool is underfunded")
	}
}
