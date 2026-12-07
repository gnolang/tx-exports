package phaigo

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"

	p "gno.land/p/g1vz74y9hqljcg0mk5rya0t6c5287qnsphtyrjqg/phaigo"
	token "gno.land/r/g1vz74y9hqljcg0mk5rya0t6c5287qnsphtyrjqg/phaigotoken"
)

const (
	selfPath = "gno.land/r/g1vz74y9hqljcg0mk5rya0t6c5287qnsphtyrjqg/phaigo"
	tokenKey = "gno.land/r/g1vz74y9hqljcg0mk5rya0t6c5287qnsphtyrjqg/phaigotoken.PHGT"
	secretA  = "correct-horse-battery-staple"
	day      = int64(86400)
)

var (
	self    = chain.PackageAddress(selfPath)
	alice   = testutils.TestAddress("alice")
	bob     = testutils.TestAddress("bob")
	carol   = testutils.TestAddress("carol")
	mallory = testutils.TestAddress("mallory")
)

func user(a address) runtime.Realm { return testing.NewUserRealm(a) }

// withSend sets the ugnot sent with the next call. The test banker does not move
// OriginSend coins, so they are issued to the realm here to mirror what the
// chain does before the call. (testing.SetRealm must be called from the test
// function itself: it applies to the calling frame.)
func withSend(send int64) {
	if send > 0 {
		testing.SetOriginSend(chain.Coins{{NativeDenom, send}})
		testing.IssueCoins(self, chain.Coins{{NativeDenom, send}})
	} else {
		testing.SetOriginSend(nil)
	}
}

func balance(a address) int64 { return banker.NewReadonlyBanker().GetCoin(a, NativeDenom) }

func hashOf(t *testing.T, s string) string {
	h, err := p.HashSecret(s)
	urequire.NoError(t, err)
	return h
}

// assertSolvent checks the realm holds exactly the ugnot it owes. The test
// banker starts every test function from zero while realm state persists, so
// every test settles the drops it opens.
func assertSolvent(t *testing.T) {
	t.Helper()
	held, owed, ok := VerifyNativeSolvency()
	if !ok || held != owed {
		t.Fatalf("held %d, owed %d", held, owed)
	}
}

// ---------- link drops ----------

func TestLinkDropInstant(cur realm, t *testing.T) {
	testing.SetRealm(user(alice))
	withSend(5_000_000)
	id := CreateLinkDropNative(cross(cur), hashOf(t, secretA), "coffee", day, false)
	uassert.Equal(t, int64(5_000_000), Liability(NativeDenom))
	assertSolvent(t)
	uassert.True(t, strings.Contains(GetLinkDropJSON(id), `"status":"open"`))

	testing.SetRealm(user(bob))
	withSend(0)
	uassert.AbortsContains(t, cur, "wrong secret", func() { ClaimLinkDrop(cross(cur), id, "not-the-right-secret") })
	before := balance(bob)
	ClaimLinkDrop(cross(cur), id, secretA)
	uassert.Equal(t, before+5_000_000, balance(bob))
	uassert.Equal(t, int64(0), Liability(NativeDenom))
	assertSolvent(t)

	testing.SetRealm(user(carol))
	withSend(0)
	uassert.AbortsContains(t, cur, "already claimed", func() { ClaimLinkDrop(cross(cur), id, secretA) })
	testing.SetRealm(user(alice))
	withSend(0)
	uassert.AbortsContains(t, cur, "already settled", func() { ReclaimLinkDrop(cross(cur), id) })
	uassert.True(t, strings.Contains(GetLinkDropJSON(id), `"status":"claimed"`))
}

func TestLinkDropCommitReveal(cur realm, t *testing.T) {
	testing.SetRealm(user(alice))
	withSend(1_000_000)
	id := CreateLinkDropNative(cross(cur), hashOf(t, secretA), "", day, true)

	// Revealing without a commitment fails, even with the right secret.
	testing.SetRealm(user(mallory))
	withSend(0)
	uassert.AbortsContains(t, cur, "commit first", func() { ClaimLinkDrop(cross(cur), id, secretA) })

	// Bob commits.
	testing.SetRealm(user(bob))
	withSend(0)
	CommitLinkClaim(cross(cur), id, p.HashCommitment(KindLink, id, string(bob), secretA))
	uassert.True(t, GetCommitBlock(KindLink, id, bob) > 0)

	// Same-block reveal fails.
	uassert.AbortsContains(t, cur, "later block", func() { ClaimLinkDrop(cross(cur), id, secretA) })

	// Mallory sees the secret and copies Bob's commitment: it is bound to Bob.
	testing.SetRealm(user(mallory))
	withSend(0)
	CommitLinkClaim(cross(cur), id, p.HashCommitment(KindLink, id, string(bob), secretA))
	testing.SkipHeights(1)
	uassert.AbortsContains(t, cur, "does not match", func() { ClaimLinkDrop(cross(cur), id, secretA) })

	// Bob reveals one block later.
	testing.SetRealm(user(bob))
	withSend(0)
	before := balance(bob)
	ClaimLinkDrop(cross(cur), id, secretA)
	uassert.Equal(t, before+1_000_000, balance(bob))
	uassert.Equal(t, int64(0), GetCommitBlock(KindLink, id, bob))
	assertSolvent(t)
}

func TestLinkDropCommitExpires(cur realm, t *testing.T) {
	testing.SetRealm(user(alice))
	withSend(1_000_000)
	id := CreateLinkDropNative(cross(cur), hashOf(t, secretA), "", 30*day, true)
	testing.SetRealm(user(bob))
	withSend(0)
	CommitLinkClaim(cross(cur), id, p.HashCommitment(KindLink, id, string(bob), secretA))
	testing.SkipHeights(CommitTTLBlocks + 1)
	uassert.AbortsContains(t, cur, "commitment expired", func() { ClaimLinkDrop(cross(cur), id, secretA) })
	// committing again works
	CommitLinkClaim(cross(cur), id, p.HashCommitment(KindLink, id, string(bob), secretA))
	testing.SkipHeights(1)
	ClaimLinkDrop(cross(cur), id, secretA)
	_, status := LinkState(id)
	uassert.Equal(t, "claimed", status)
}

func TestLinkDropReclaimAndExpiry(cur realm, t *testing.T) {
	testing.SetRealm(user(alice))
	withSend(2_000_000)
	id := CreateLinkDropNative(cross(cur), hashOf(t, secretA), "", 60, false)

	testing.SetRealm(user(mallory))
	withSend(0)
	uassert.AbortsContains(t, cur, "only the creator", func() { ReclaimLinkDrop(cross(cur), id) })

	testing.SkipHeights(13) // 65s
	testing.SetRealm(user(bob))
	withSend(0)
	uassert.AbortsContains(t, cur, "expired", func() { ClaimLinkDrop(cross(cur), id, secretA) })

	testing.SetRealm(user(alice))
	withSend(0)
	before := balance(alice)
	ReclaimLinkDrop(cross(cur), id)
	uassert.Equal(t, before+2_000_000, balance(alice))
	uassert.AbortsContains(t, cur, "already settled", func() { ReclaimLinkDrop(cross(cur), id) })
	assertSolvent(t)

	// creator can cancel before expiry too
	testing.SetRealm(user(alice))
	withSend(1_000)
	id2 := CreateLinkDropNative(cross(cur), hashOf(t, secretA), "", day, false)
	testing.SetRealm(user(alice))
	withSend(0)
	ReclaimLinkDrop(cross(cur), id2)
	testing.SetRealm(user(bob))
	withSend(0)
	uassert.AbortsContains(t, cur, "reclaimed", func() { ClaimLinkDrop(cross(cur), id2, secretA) })
}

func TestCreateValidation(cur realm, t *testing.T) {
	h := hashOf(t, secretA)
	testing.SetRealm(user(alice))
	withSend(0)
	uassert.AbortsContains(t, cur, "attach a positive ugnot", func() { CreateLinkDropNative(cross(cur), h, "", day, false) })

	testing.SetOriginSend(chain.Coins{{NativeDenom, 10}, {"uother", 5}})
	uassert.AbortsContains(t, cur, "no other coins", func() { CreateLinkDropNative(cross(cur), h, "", day, false) })

	testing.SetRealm(user(alice))
	withSend(10)
	uassert.AbortsContains(t, cur, "64 lowercase hex", func() { CreateLinkDropNative(cross(cur), strings.ToUpper(h), "", day, false) })
	uassert.AbortsContains(t, cur, "expiry", func() { CreateLinkDropNative(cross(cur), h, "", 59, false) })
	uassert.AbortsContains(t, cur, "expiry", func() { CreateLinkDropNative(cross(cur), h, "", MaxExpirySeconds+1, false) })
	uassert.AbortsContains(t, cur, "memo", func() { CreateLinkDropNative(cross(cur), h, strings.Repeat("x", 141), day, false) })

	testing.SetRealm(user(alice))
	withSend(10)
	uassert.AbortsContains(t, cur, "does not accept coins", func() { ClaimLinkDrop(cross(cur), 1, secretA) })
}

// A realm (or maketx-run script) in front of us could keep the attached coins,
// so native deposits from anything but a direct user call are refused.
func TestNativeDepositFromRealmRefused(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/attacker/wrapper"))
	testing.SetOriginSend(chain.Coins{{NativeDenom, 1_000_000}})
	uassert.AbortsContains(t, cur, "direct user call", func() {
		CreateLinkDropNative(cross(cur), hashOf(t, secretA), "", day, false)
	})
	uassert.AbortsContains(t, cur, "direct user call", func() {
		BatchSendNative(cross(cur), string(bob), "1000000", "")
	})
}

// ---------- red packets ----------

func TestRedPacketEqual(cur realm, t *testing.T) {
	testing.SetRealm(user(alice))
	withSend(3_000_000)
	uassert.AbortsContains(t, cur, "divisible", func() {
		CreateRedPacketNative(cross(cur), 7, false, 0, "", "", day, false)
	})
	id := CreateRedPacketNative(cross(cur), 3, false, 0, "", "gm", day, false)

	for _, u := range []address{bob, carol, mallory} {
		testing.SetRealm(user(u))
		withSend(0)
		uassert.Equal(t, int64(1_000_000), ClaimRedPacket(cross(cur), id, ""))
	}
	testing.SetRealm(user(alice))
	withSend(0)
	uassert.AbortsContains(t, cur, "empty", func() { ClaimRedPacket(cross(cur), id, "") })
	rem, slots, open := PacketState(id)
	uassert.Equal(t, int64(0), rem)
	uassert.Equal(t, int64(0), slots)
	uassert.False(t, open)
	claimed, amt := HasClaimedPacket(id, carol)
	uassert.True(t, claimed)
	uassert.Equal(t, int64(1_000_000), amt)
	assertSolvent(t)
}

func TestRedPacketRandomConservation(cur realm, t *testing.T) {
	const slots = 25
	const total = int64(10_000_003)
	testing.SetRealm(user(alice))
	withSend(total)
	id := CreateRedPacketNative(cross(cur), slots, true, 100, "", "", day, false)

	var sum int64
	for i := 0; i < slots; i++ {
		u := testutils.TestAddress("claimer" + strconv.Itoa(i))
		testing.SetRealm(user(u))
		withSend(0)
		before := balance(u)
		share := ClaimRedPacket(cross(cur), id, "")
		uassert.True(t, share >= 100, "share below minUnit")
		uassert.Equal(t, before+share, balance(u))
		sum += share
		testing.SkipHeights(1)
	}
	uassert.Equal(t, total, sum, "pool must be paid out exactly")
	rem, _, _ := PacketState(id)
	uassert.Equal(t, int64(0), rem)
	assertSolvent(t)
}

func TestRedPacketDoubleClaimAndSecret(cur realm, t *testing.T) {
	testing.SetRealm(user(alice))
	withSend(1_000_000)
	id := CreateRedPacketNative(cross(cur), 4, true, 1, hashOf(t, secretA), "", day, false)
	testing.SetRealm(user(bob))
	withSend(0)
	uassert.AbortsContains(t, cur, "wrong secret", func() { ClaimRedPacket(cross(cur), id, "") })
	ClaimRedPacket(cross(cur), id, secretA)
	uassert.AbortsContains(t, cur, "already claimed", func() { ClaimRedPacket(cross(cur), id, secretA) })
	for _, u := range []address{carol, mallory, alice} {
		testing.SetRealm(user(u))
		ClaimRedPacket(cross(cur), id, secretA)
	}
	assertSolvent(t)
}

func TestRedPacketCommitDoesNotLockSlots(cur realm, t *testing.T) {
	testing.SetRealm(user(alice))
	withSend(2_000_000)
	uassert.AbortsContains(t, cur, "needs a secret", func() {
		CreateRedPacketNative(cross(cur), 2, false, 0, "", "", day, true)
	})
	id := CreateRedPacketNative(cross(cur), 2, false, 0, hashOf(t, secretA), "", day, true)

	// Many commitments from addresses that never reveal.
	for i := 0; i < 10; i++ {
		u := testutils.TestAddress("spam" + strconv.Itoa(i))
		testing.SetRealm(user(u))
		withSend(0)
		CommitPacketClaim(cross(cur), id, p.HashCommitment(KindPacket, id, string(u), "whatever-whatever"))
	}
	_, slots, _ := PacketState(id)
	uassert.Equal(t, int64(2), slots, "commitments must not reserve slots")

	testing.SetRealm(user(bob))
	withSend(0)
	CommitPacketClaim(cross(cur), id, p.HashCommitment(KindPacket, id, string(bob), secretA))
	testing.SetRealm(user(carol))
	withSend(0)
	CommitPacketClaim(cross(cur), id, p.HashCommitment(KindPacket, id, string(carol), secretA))
	testing.SkipHeights(1)
	testing.SetRealm(user(bob))
	withSend(0)
	ClaimRedPacket(cross(cur), id, secretA)
	testing.SetRealm(user(carol))
	withSend(0)
	ClaimRedPacket(cross(cur), id, secretA)
	_, slots, open := PacketState(id)
	uassert.Equal(t, int64(0), slots)
	uassert.False(t, open)
}

func TestRedPacketReclaim(cur realm, t *testing.T) {
	testing.SetRealm(user(alice))
	withSend(900)
	id := CreateRedPacketNative(cross(cur), 3, false, 0, "", "", 60, false)
	testing.SetRealm(user(bob))
	withSend(0)
	ClaimRedPacket(cross(cur), id, "")

	testing.SetRealm(user(alice))
	withSend(0)
	uassert.AbortsContains(t, cur, "not expired", func() { ReclaimRedPacket(cross(cur), id) })
	testing.SkipHeights(13)
	testing.SetRealm(user(mallory))
	withSend(0)
	uassert.AbortsContains(t, cur, "only the creator", func() { ReclaimRedPacket(cross(cur), id) })
	testing.SetRealm(user(carol))
	withSend(0)
	uassert.AbortsContains(t, cur, "expired", func() { ClaimRedPacket(cross(cur), id, "") })
	testing.SetRealm(user(alice))
	withSend(0)
	before := balance(alice)
	uassert.Equal(t, int64(600), ReclaimRedPacket(cross(cur), id))
	uassert.Equal(t, before+600, balance(alice))
	uassert.AbortsContains(t, cur, "already reclaimed", func() { ReclaimRedPacket(cross(cur), id) })
	assertSolvent(t)
}

func TestRedPacketValidation(cur realm, t *testing.T) {
	testing.SetRealm(user(alice))
	withSend(100)
	uassert.AbortsContains(t, cur, "slots", func() { CreateRedPacketNative(cross(cur), 0, true, 1, "", "", day, false) })
	uassert.AbortsContains(t, cur, "slots", func() { CreateRedPacketNative(cross(cur), MaxPacketSlots+1, true, 1, "", "", day, false) })
	uassert.AbortsContains(t, cur, "cover slots", func() { CreateRedPacketNative(cross(cur), 10, true, 11, "", "", day, false) })
}

// ---------- batch send ----------

func TestBatchSendNative(cur realm, t *testing.T) {
	b0, c0 := balance(bob), balance(carol)
	testing.SetRealm(user(alice))
	withSend(3_500)
	id := BatchSendNative(cross(cur), string(bob)+", "+string(carol), "1000,2500", "payroll")
	uassert.Equal(t, b0+1_000, balance(bob))
	uassert.Equal(t, c0+2_500, balance(carol))
	uassert.True(t, strings.Contains(GetBatchJSON(id), `"recipients":2`))
	assertSolvent(t)
}

func TestBatchSendValidation(cur realm, t *testing.T) {
	testing.SetRealm(user(alice))
	withSend(100)
	uassert.AbortsContains(t, cur, "must equal", func() { BatchSendNative(cross(cur), string(bob), "99", "") })
	uassert.AbortsContains(t, cur, "different lengths", func() { BatchSendNative(cross(cur), string(bob)+","+string(carol), "100", "") })
	uassert.AbortsContains(t, cur, "invalid address", func() { BatchSendNative(cross(cur), "g1nope", "100", "") })
	uassert.AbortsContains(t, cur, "invalid amount", func() { BatchSendNative(cross(cur), string(bob), "-100", "") })
	uassert.AbortsContains(t, cur, "invalid amount", func() { BatchSendNative(cross(cur), string(bob), "0", "") })
	uassert.AbortsContains(t, cur, "overflows", func() {
		BatchSendNative(cross(cur), string(bob)+","+string(carol), "9223372036854775807,1", "")
	})
	many := make([]string, MaxBatchRecipients+1)
	amts := make([]string, MaxBatchRecipients+1)
	for i := range many {
		many[i] = string(bob)
		amts[i] = "1"
	}
	uassert.AbortsContains(t, cur, "list too long", func() {
		BatchSendNative(cross(cur), strings.Join(many, ","), strings.Join(amts, ","), "")
	})
}

// ---------- merkle airdrops ----------

// Tree over (0, bob, 1000), (1, carol, 2000), (2, alice, 3000).
func buildTree() (root string, proofs [3][]string) {
	l0 := p.HashMerkleLeaf(0, string(bob), 1000)
	l1 := p.HashMerkleLeaf(1, string(carol), 2000)
	l2 := p.HashMerkleLeaf(2, string(alice), 3000)
	n01 := p.HashMerklePair(l0, l1)
	r := p.HashMerklePair(n01, l2)
	h := func(b [32]byte) string {
		const hexd = "0123456789abcdef"
		out := make([]byte, 64)
		for i, c := range b {
			out[i*2], out[i*2+1] = hexd[c>>4], hexd[c&0xf]
		}
		return string(out)
	}
	proofs[0] = []string{h(l1), h(l2)}
	proofs[1] = []string{h(l0), h(l2)}
	proofs[2] = []string{h(n01)}
	return h(r), proofs
}

func TestMerkleAirdrop(cur realm, t *testing.T) {
	root, proofs := buildTree()
	testing.SetRealm(user(alice))
	withSend(6_000)
	id := CreateMerkleAirdropNative(cross(cur), root, "season 1", day)

	// mallory replays bob's proof: the leaf is rebuilt with mallory's address
	testing.SetRealm(user(mallory))
	withSend(0)
	uassert.AbortsContains(t, cur, "invalid merkle proof", func() {
		ClaimMerkleAirdrop(cross(cur), id, 0, 1000, strings.Join(proofs[0], ","))
	})

	testing.SetRealm(user(bob))
	withSend(0)
	uassert.AbortsContains(t, cur, "invalid merkle proof", func() {
		ClaimMerkleAirdrop(cross(cur), id, 0, 1001, strings.Join(proofs[0], ","))
	})
	b0 := balance(bob)
	ClaimMerkleAirdrop(cross(cur), id, 0, 1000, strings.Join(proofs[0], ","))
	uassert.Equal(t, b0+1000, balance(bob))
	uassert.True(t, IsAirdropIndexClaimed(id, 0))
	uassert.AbortsContains(t, cur, "already claimed", func() {
		ClaimMerkleAirdrop(cross(cur), id, 0, 1000, strings.Join(proofs[0], ","))
	})

	testing.SetRealm(user(carol))
	withSend(0)
	ClaimMerkleAirdrop(cross(cur), id, 1, 2000, strings.Join(proofs[1], ","))
	assertSolvent(t)

	// alice's share is left; reclaim only after expiry
	testing.SetRealm(user(alice))
	withSend(0)
	uassert.AbortsContains(t, cur, "not expired", func() { ReclaimMerkleAirdrop(cross(cur), id) })
	testing.SkipHeights(day/5 + 1)
	uassert.AbortsContains(t, cur, "expired", func() {
		ClaimMerkleAirdrop(cross(cur), id, 2, 3000, strings.Join(proofs[2], ","))
	})
	uassert.Equal(t, int64(3000), ReclaimMerkleAirdrop(cross(cur), id))
	assertSolvent(t)
}

func TestMerkleAirdropUnderfunded(cur realm, t *testing.T) {
	root, proofs := buildTree()
	testing.SetRealm(user(alice))
	withSend(1_500) // tree promises 6000
	id := CreateMerkleAirdropNative(cross(cur), root, "", day)
	testing.SetRealm(user(bob))
	withSend(0)
	ClaimMerkleAirdrop(cross(cur), id, 0, 1000, strings.Join(proofs[0], ","))
	testing.SetRealm(user(carol))
	withSend(0)
	uassert.AbortsContains(t, cur, "invalid amount", func() {
		ClaimMerkleAirdrop(cross(cur), id, 1, 2000, strings.Join(proofs[1], ","))
	})
	assertSolvent(t)
	testing.SkipHeights(day/5 + 1)
	testing.SetRealm(user(alice))
	uassert.Equal(t, int64(500), ReclaimMerkleAirdrop(cross(cur), id))
	assertSolvent(t)
}

// ---------- GRC20 ----------

func TestGRC20LinkDrop(cur realm, t *testing.T) {
	testing.SetRealm(user(alice))
	withSend(0)
	token.Faucet(cross(cur))
	token.Approve(cross(cur), self, 500)
	testing.SetRealm(user(alice))
	withSend(0)
	uassert.AbortsContains(t, cur, "not registered", func() {
		CreateLinkDropGRC20(cross(cur), "gno.land/r/nope.NOPE", 500, hashOf(t, secretA), "", day, false)
	})
	uassert.AbortsContains(t, cur, "insufficient allowance", func() {
		CreateLinkDropGRC20(cross(cur), tokenKey, 501, hashOf(t, secretA), "", day, false)
	})
	id := CreateLinkDropGRC20(cross(cur), tokenKey, 500, hashOf(t, secretA), "", day, false)
	uassert.Equal(t, int64(500), Liability(tokenKey))
	uassert.Equal(t, int64(500), token.BalanceOf(self))

	testing.SetRealm(user(bob))
	withSend(0)
	ClaimLinkDrop(cross(cur), id, secretA)
	uassert.Equal(t, int64(500), token.BalanceOf(bob))
	uassert.Equal(t, int64(0), Liability(tokenKey))
	uassert.Equal(t, int64(0), token.BalanceOf(self))
}

func TestGRC20RedPacketAndAirdrop(cur realm, t *testing.T) {
	testing.SetRealm(user(alice))
	withSend(0)
	token.Faucet(cross(cur))
	token.Approve(cross(cur), self, 10_000)
	testing.SetRealm(user(alice))
	withSend(0)
	pid := CreateRedPacketGRC20(cross(cur), tokenKey, 4_000, 4, true, 10, "", "", day, false)
	root, proofs := buildTree()
	aid := CreateMerkleAirdropGRC20(cross(cur), tokenKey, 6_000, root, "", day)
	uassert.Equal(t, int64(10_000), Liability(tokenKey))

	var paid int64
	for _, u := range []address{bob, carol, mallory, alice} {
		testing.SetRealm(user(u))
		withSend(0)
		paid += ClaimRedPacket(cross(cur), pid, "")
	}
	uassert.Equal(t, int64(4_000), paid)

	testing.SetRealm(user(carol))
	withSend(0)
	ClaimMerkleAirdrop(cross(cur), aid, 1, 2000, strings.Join(proofs[1], ","))
	uassert.Equal(t, int64(4_000), Liability(tokenKey))
	uassert.Equal(t, Liability(tokenKey), token.BalanceOf(self))
}

func TestGRC20Batch(cur realm, t *testing.T) {
	testing.SetRealm(user(alice))
	withSend(0)
	token.Faucet(cross(cur))
	token.Approve(cross(cur), self, 300)
	b0, s0 := token.BalanceOf(bob), token.BalanceOf(self)
	testing.SetRealm(user(alice))
	withSend(0)
	BatchSendGRC20(cross(cur), tokenKey, string(bob)+","+string(carol), "100,200", "")
	uassert.Equal(t, b0+100, token.BalanceOf(bob))
	uassert.Equal(t, s0, token.BalanceOf(self), "batch never holds tokens")
	testing.SetRealm(user(alice))
	withSend(5)
	uassert.AbortsContains(t, cur, "does not accept coins", func() {
		BatchSendGRC20(cross(cur), tokenKey, string(bob), "1", "")
	})
}

// ---------- queries & render ----------

func TestQueriesAndRender(cur realm, t *testing.T) {
	testing.SetRealm(user(alice))
	withSend(2_000)
	pid := CreateRedPacketNative(cross(cur), 2, true, 1, "", "<b>hi</b> [x](y)", day, false)
	testing.SetRealm(user(bob))
	withSend(0)
	ClaimRedPacket(cross(cur), pid, "")

	js := GetRedPacketJSON(pid)
	uassert.True(t, strings.Contains(js, `"recentClaims":[{"claimer":"`+string(bob)+`"`))
	uassert.True(t, strings.Contains(js, `<b>`), "memo is JSON-escaped")
	uassert.Equal(t, "null", GetRedPacketJSON(999999))

	created := GetCreatorDropsJSON(alice)
	uassert.True(t, strings.HasPrefix(created, "[{"), created)
	testing.SetRealm(user(carol))
	ClaimRedPacket(cross(cur), pid, "")
	stats := GetProtocolStatsJSON()
	uassert.True(t, strings.Contains(stats, `"solvent":true`), stats)

	page := Render("packet/" + strconv.FormatUint(pid, 10))
	uassert.True(t, strings.Contains(page, "data:image/svg+xml;base64,"), page)
	uassert.False(t, strings.Contains(page, "<b>"), "memo is sanitized")
	uassert.True(t, strings.Contains(Render(""), "# Phaigo"), "home")
	uassert.True(t, strings.Contains(Render("creator/"+string(alice)), "packet"), "creator page")
	uassert.True(t, strings.Contains(Render("link/abc"), "Not found"))
	uassert.True(t, strings.Contains(Render("creator/notanaddress"), "Not found"))
	uassert.True(t, strings.Contains(Render("packet/1/extra"), "Not found"))
}

func TestSetWebAppURL(cur realm, t *testing.T) {
	testing.SetRealm(user(mallory))
	withSend(0)
	uassert.AbortsContains(t, cur, "only the deployer", func() { SetWebAppURL(cross(cur), "https://evil.example") })
}
