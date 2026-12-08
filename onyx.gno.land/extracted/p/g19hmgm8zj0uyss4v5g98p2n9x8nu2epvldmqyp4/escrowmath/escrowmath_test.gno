package escrowmath

import (
	"testing"

	"gno.land/p/nt/uassert/v0"
)

func TestSplitBpsExactAndOverflowSafe(t *testing.T) {
	net, fee, err := SplitBps(1_000_000, 250) // 1 GNOT at 2.5%
	uassert.NoError(t, err)
	uassert.Equal(t, int64(975_000), net)
	uassert.Equal(t, int64(25_000), fee)
	uassert.Equal(t, int64(1_000_000), net+fee)

	// Dust-preserving odd amount
	net2, fee2, err2 := SplitBps(101, 333)
	uassert.NoError(t, err2)
	uassert.Equal(t, int64(3), fee2)
	uassert.Equal(t, int64(98), net2)
	uassert.Equal(t, int64(101), net2+fee2)

	// Very large int64 near MaxInt64/2 must not overflow
	large := int64(1_000_000_000_000_000_000)
	net3, fee3, err3 := SplitBps(large, 250)
	uassert.NoError(t, err3)
	uassert.Equal(t, int64(25_000_000_000_000_000), fee3)
	uassert.Equal(t, large-fee3, net3)

	// Invalid inputs
	_, _, errNeg := SplitBps(-1, 250)
	uassert.ErrorContains(t, errNeg, "negative")
	_, _, errBps := SplitBps(1000, 10001)
	uassert.ErrorContains(t, errBps, "basis points")
}

func TestSeverityAndDistributeByWeights(t *testing.T) {
	w, rep, err := SeverityWeightBps("Critical")
	uassert.NoError(t, err)
	uassert.Equal(t, int64(10000), w)
	uassert.Equal(t, uint64(100), rep)

	_, _, errBad := SeverityWeightBps("cosmic")
	uassert.ErrorContains(t, errBad, "severity")

	payouts, errDist := DistributeByWeights(1000, []int64{3, 2, 1})
	uassert.NoError(t, errDist)
	uassert.Equal(t, 3, len(payouts))
	// 500 + 333 + 166 = 999 -> +1 dust to index 0 => 501
	uassert.Equal(t, int64(501), payouts[0])
	uassert.Equal(t, int64(333), payouts[1])
	uassert.Equal(t, int64(166), payouts[2])
	uassert.Equal(t, int64(1000), payouts[0]+payouts[1]+payouts[2])
}

func TestCommitRevealDigestAndDomainSeparation(t *testing.T) {
	alice := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	mallory := address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")

	digest, err := ComputeCommitDigest(42, alice, "entropy-99", "ipfs://bafybeigdyrzt5sfp7udm7hu76uh7y26nf3efuylqabf3oclgtqy55fbzdi")
	uassert.NoError(t, err)
	uassert.True(t, IsValidSHA256Hex(digest))

	ok, errVerify := VerifyCommitDigest(42, alice, "entropy-99", "ipfs://bafybeigdyrzt5sfp7udm7hu76uh7y26nf3efuylqabf3oclgtqy55fbzdi", digest)
	uassert.NoError(t, errVerify)
	uassert.True(t, ok)

	// Frontrunner attack: Mallory tries to reveal Alice's exact salt & reportURI
	okFrontrun, errFrontrun := VerifyCommitDigest(42, mallory, "entropy-99", "ipfs://bafybeigdyrzt5sfp7udm7hu76uh7y26nf3efuylqabf3oclgtqy55fbzdi", digest)
	uassert.NoError(t, errFrontrun)
	uassert.False(t, okFrontrun)

	// Cross-bounty replay attack
	okReplay, errReplay := VerifyCommitDigest(43, alice, "entropy-99", "ipfs://bafybeigdyrzt5sfp7udm7hu76uh7y26nf3efuylqabf3oclgtqy55fbzdi", digest)
	uassert.NoError(t, errReplay)
	uassert.False(t, okReplay)

	// Invalid hex format rejected
	uassert.False(t, IsValidSHA256Hex("ABCD"))
	_, errBadHex := VerifyCommitDigest(42, alice, "entropy-99", "ipfs://x", "not-hex")
	uassert.ErrorContains(t, errBadHex, "64 lowercase hex")
}
