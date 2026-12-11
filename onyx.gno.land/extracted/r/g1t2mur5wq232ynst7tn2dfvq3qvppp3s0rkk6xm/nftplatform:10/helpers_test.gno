package nftplatform

import (
	"chain"
	"chain/banker"
	"testing"

	"gno.land/p/nt/grc721/v0"
)

var (
	testDeployer = address("g1r0mlnkc05z0fv49km99z60qnp95tengyqfdr02")
	testAlice    = address("g1h2y7mn4d8w5ed08kqt8sdd7tp4j96eahyn6yan")
	testBob      = address("g1jy9ajp3mqdrcsklfgeafqpfr0nn2ypejnexzv6")
	testCarol    = address("g1kscyved3wru62zz4dpgncy7cs5wju8kcydzssk")
)

// resetContract builds a fresh token/ledger and clears all package state.
func resetContract(cur realm, t *testing.T) {
	token, ledger = grc721.NewToken("Gno NFT Gambling", "GNFT", 0, cur)

	deployer = testDeployer
	mintingClosed = false

	commitHash = nil
	revealedSeed = nil
	revealed = false

	instantPool = 0
	rarityPool = 0
	grandRafflePool = 0

	walletMintCount = make(map[address]uint64)
	walletTokens = make(map[address][]uint64)
	allTokenIDs = []uint64{}

	listings = make(map[uint64]uint64)
	listingSellers = make(map[uint64]address)

	goldenSetClaimed = false
	claimedInstantWins = make(map[uint64]bool)
	claimedRaffleTickets = make(map[uint64]bool)
	raffleClaimedCount = 0
	winningTicketIDs = nil
	raffleDrawn = false
}

// NOTE: Gno's testing.SetRealm only patches the frame that calls it, so tests
// must call it directly in the test body (not from a helper) before crossing
// into the realm. These helpers assume the caller realm is already set.
func payUgnot(amount uint64) {
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: int64(amount)}})
}

const testRealmPath = "gno.land/r/g1t2mur5wq232ynst7tn2dfvq3qvppp3s0rkk6xm/nftplatform"

func realmAddress() address {
	return chain.PackageAddress(testRealmPath)
}

// fundRealm mimics the chain crediting a message's send to the realm address.
// NOTE: testing.SetRealm mutates the test's `cur` in place, so cur.Address()
// is not reliable here; derive the package address from the realm path.
func fundRealm(cur realm, amount uint64) {
	testing.IssueCoins(realmAddress(), chain.Coins{{Denom: "ugnot", Amount: int64(amount)}})
}

func ugnotBalanceOf(cur realm, addr address) int64 {
	b := banker.NewReadonlyBanker()
	return b.GetCoin(addr, "ugnot")
}

func mintAs(cur realm, t *testing.T) uint64 {
	t.Helper()
	payUgnot(mintPrice)
	fundRealm(cur, mintPrice)
	return Mint(cross(cur))
}

// mustPanic asserts that fn panics or aborts. Gno's revive() builtin catches
// aborts that cross realm boundaries, which defer/recover cannot.
func mustPanic(t *testing.T, label string, fn func()) {
	t.Helper()
	if r := revive(fn); r == nil {
		t.Fatalf("%s: expected panic, got none", label)
	}
}

// hexEncode is a tiny local encoder so tests do not depend on stdlib helpers.
func hexEncode(data []byte) string {
	const table = "0123456789abcdef"
	out := make([]byte, len(data)*2)
	for i, b := range data {
		out[i*2] = table[b>>4]
		out[i*2+1] = table[b&0x0f]
	}
	return string(out)
}
