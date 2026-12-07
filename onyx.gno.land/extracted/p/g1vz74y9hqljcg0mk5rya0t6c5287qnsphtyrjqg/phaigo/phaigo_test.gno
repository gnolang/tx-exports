package phaigo

import (
	"encoding/hex"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

// Values below mirror testdata/vectors.json, which was produced by an
// independent Node.js implementation and is also checked by the web tests.

func TestHashSecretVectors(t *testing.T) {
	h, err := HashSecret("abcdefghijklmnop")
	urequire.NoError(t, err)
	uassert.Equal(t, "57aad03901b46fcb5fb7e58bdee8b76bbc28cfad60d8e640d564c94bc43860e9", h)

	h, err = HashSecret("k3Jv9Qz0bXwT1sYp8LmN4aR6uE2cH7dF5gK0iO3jW1q")
	urequire.NoError(t, err)
	uassert.Equal(t, "7e3f5d8da62bfabc87a83d83caa0cf6be62ccdb575a2506a6a7baf11fab391c7", h)
}

func TestHashSecretLength(t *testing.T) {
	_, err := HashSecret("")
	uassert.ErrorIs(t, err, ErrSecretLength)
	_, err = HashSecret("short")
	uassert.ErrorIs(t, err, ErrSecretLength)
	_, err = HashSecret(strings.Repeat("a", 129))
	uassert.ErrorIs(t, err, ErrSecretLength)
	_, err = HashSecret(strings.Repeat("a", 128))
	uassert.NoError(t, err)
}

func TestHashCommitmentVectors(t *testing.T) {
	uassert.Equal(t, "616af58f7fd496c4bd4e643b5023de1b1036bab425664356ee37113763926802",
		HashCommitment("link", 7, "g1wdjkuer9wgc47h6lta047h6lta047h6l56jtjc", "abcdefghijklmnop"))
	uassert.Equal(t, "147d51727f48c5f8653e521dc40c21918612f9d992df5bf263276f55c519aa8d",
		HashCommitment("packet", 12, "g1wfjkx6tsd9jkuap3ta047h6lta047h6lkk20gv", "abcdefghijklmnop"))
}

func TestCommitmentBindsEveryField(t *testing.T) {
	base := HashCommitment("link", 1, "g1a", "secretsecretsecret")
	uassert.NotEqual(t, base, HashCommitment("packet", 1, "g1a", "secretsecretsecret"))
	uassert.NotEqual(t, base, HashCommitment("link", 2, "g1a", "secretsecretsecret"))
	uassert.NotEqual(t, base, HashCommitment("link", 1, "g1b", "secretsecretsecret"))
	uassert.NotEqual(t, base, HashCommitment("link", 1, "g1a", "secretsecretsecreT"))
}

const (
	addr0 = "g1vz74y9hqljcg0mk5rya0t6c5287qnsphtyrjqg"
	addr1 = "g1wdjkuer9wgc47h6lta047h6lta047h6l56jtjc"
	addr2 = "g1wfjkx6tsd9jkuap3ta047h6lta047h6lkk20gv"
	leaf0 = "318221e6aa6210d8d6b0c58f08922e33f8cec9219582a1fda46bf8e893dc117f"
	leaf1 = "9ea092c9bb2a4117fad2d2cd5653f2e5dce5fb0239220ade10e1a2f2d65b52a9"
	leaf2 = "22efd31f9463951dd7db987a6789e72ff1d47067d95ab0165a25c5e1998685e3"
	node1 = "20f87e521b8dd47ce09d1451109843e6d25d1a59dba594f0e9c09716ff3f02bb"
	root3 = "d7f67df1b96d8e26503f22e7be53c0703e5f07a98f7f40b8e8e7c80bb77cd903"
)

func hexOf(b [32]byte) string { return hex.EncodeToString(b[:]) }

func TestMerkleVectors(t *testing.T) {
	l0 := HashMerkleLeaf(0, addr0, 1000)
	l1 := HashMerkleLeaf(1, addr1, 2000)
	l2 := HashMerkleLeaf(2, addr2, 3000)
	uassert.Equal(t, leaf0, hexOf(l0))
	uassert.Equal(t, leaf1, hexOf(l1))
	uassert.Equal(t, leaf2, hexOf(l2))
	uassert.Equal(t, node1, hexOf(HashMerklePair(l0, l1)))
	uassert.Equal(t, node1, hexOf(HashMerklePair(l1, l0)), "pair hash is order independent")

	uassert.True(t, VerifyMerkleProof(root3, l0, []string{leaf1, leaf2}))
	uassert.True(t, VerifyMerkleProof(root3, l1, []string{leaf0, leaf2}))
	uassert.True(t, VerifyMerkleProof(root3, l2, []string{node1}))
}

func TestMerkleRejects(t *testing.T) {
	l0 := HashMerkleLeaf(0, addr0, 1000)
	// tampered amount, index or address
	uassert.False(t, VerifyMerkleProof(root3, HashMerkleLeaf(0, addr0, 1001), []string{leaf1, leaf2}))
	uassert.False(t, VerifyMerkleProof(root3, HashMerkleLeaf(1, addr0, 1000), []string{leaf1, leaf2}))
	uassert.False(t, VerifyMerkleProof(root3, HashMerkleLeaf(0, addr1, 1000), []string{leaf1, leaf2}))
	// someone else's proof
	uassert.False(t, VerifyMerkleProof(root3, l0, []string{node1}))
	// malformed inputs
	uassert.False(t, VerifyMerkleProof(strings.ToUpper(root3), l0, []string{leaf1, leaf2}))
	uassert.False(t, VerifyMerkleProof(root3, l0, []string{leaf1, "zz"}))
	uassert.False(t, VerifyMerkleProof(root3[:62], l0, []string{leaf1, leaf2}))
	long := make([]string, MaxProofDepth+1)
	for i := range long {
		long[i] = leaf1
	}
	uassert.False(t, VerifyMerkleProof(root3, l0, long))
}

func TestSingleLeafTree(t *testing.T) {
	l := HashMerkleLeaf(0, addr0, 5)
	uassert.True(t, VerifyMerkleProof(hexOf(l), l, []string{}))
}

func TestParseProof(t *testing.T) {
	p, err := ParseProof("")
	urequire.NoError(t, err)
	uassert.Equal(t, 0, len(p))

	p, err = ParseProof(leaf1 + ", " + leaf2)
	urequire.NoError(t, err)
	uassert.Equal(t, 2, len(p))
	uassert.Equal(t, leaf2, p[1])

	_, err = ParseProof(leaf1 + ",nothex")
	uassert.ErrorIs(t, err, ErrBadHash)
	_, err = ParseProof(strings.Repeat(leaf1+",", MaxProofDepth) + leaf1)
	uassert.ErrorIs(t, err, ErrProofTooDeep)
}

func TestSafeMath(t *testing.T) {
	_, ok := SafeAddInt64(maxInt64, 1)
	uassert.False(t, ok)
	_, ok = SafeAddInt64(minInt64, -1)
	uassert.False(t, ok)
	v, ok := SafeAddInt64(maxInt64-1, 1)
	uassert.True(t, ok)
	uassert.Equal(t, maxInt64, v)

	_, ok = SafeMulInt64(maxInt64/2+1, 2)
	uassert.False(t, ok)
	_, ok = SafeMulInt64(minInt64, -1)
	uassert.False(t, ok)
	v, ok = SafeMulInt64(500, 1_000_000)
	uassert.True(t, ok)
	uassert.Equal(t, int64(500_000_000), v)

	uassert.Error(t, ValidatePositiveAmount(0))
	uassert.Error(t, ValidatePositiveAmount(-5))
	uassert.NoError(t, ValidatePositiveAmount(1))
}

func TestPacketShareBadParams(t *testing.T) {
	var e [32]byte
	_, err := ComputePacketShare(10, 0, 1, e)
	uassert.Error(t, err)
	_, err = ComputePacketShare(10, 2, 0, e)
	uassert.Error(t, err)
	_, err = ComputePacketShare(9, 10, 1, e)
	uassert.Error(t, err)
	_, err = ComputePacketShare(maxInt64, 3, maxInt64, e)
	uassert.Error(t, err, "slots*minUnit overflow is rejected")
}

func TestPacketShareLastSlotTakesRest(t *testing.T) {
	var e [32]byte
	v, err := ComputePacketShare(777, 1, 1, e)
	urequire.NoError(t, err)
	uassert.Equal(t, int64(777), v)
}

// Property test: for many pools, simulate every claim and check bounds and
// exact conservation.
func TestPacketShareConservation(t *testing.T) {
	for iter := 0; iter < 1000; iter++ {
		seed := "seed-" + strconv.Itoa(iter)
		e0 := PacketEntropy(seed, uint64(iter), 0, "x", 0, 0)
		slots := int64(e0[0]%50) + 1
		minUnit := int64(e0[1]%5) + 1
		total := slots*minUnit + int64(e0[2])*int64(e0[3]+1)

		rem, remSlots := total, slots
		var sum int64
		for i := int64(0); i < slots; i++ {
			e := PacketEntropy(seed, uint64(iter), i, "claimer"+strconv.Itoa(int(i)), int64(i), int64(i))
			share, err := ComputePacketShare(rem, remSlots, minUnit, e)
			urequire.NoError(t, err)
			if share < minUnit {
				t.Fatalf("iter %d: share %d below minUnit %d", iter, share, minUnit)
			}
			if remSlots > 1 {
				if limit := (rem / remSlots) * 2; share > limit && share > minUnit {
					t.Fatalf("iter %d: share %d above double mean %d", iter, share, limit)
				}
			}
			rem -= share
			remSlots--
			if rem < remSlots*minUnit {
				t.Fatalf("iter %d: remaining %d cannot cover %d slots", iter, rem, remSlots)
			}
			sum += share
		}
		if sum != total || rem != 0 {
			t.Fatalf("iter %d: paid %d of %d, %d left", iter, sum, total, rem)
		}
	}
}

func TestPacketShareExtremes(t *testing.T) {
	var e [32]byte
	for i := range e {
		e[i] = 0xff
	}
	v, err := ComputePacketShare(maxInt64, 2, 1, e)
	urequire.NoError(t, err)
	uassert.True(t, v >= 1 && v <= maxInt64-1)

	// exact reservation: every slot must get exactly minUnit
	v, err = ComputePacketShare(30, 3, 10, e)
	urequire.NoError(t, err)
	uassert.Equal(t, int64(10), v)
}

func TestPercentAndSVG(t *testing.T) {
	uassert.Equal(t, int64(0), Percent(0, 10))
	uassert.Equal(t, int64(33), Percent(1, 3))
	uassert.Equal(t, int64(100), Percent(11, 10))
	uassert.Equal(t, int64(0), Percent(5, 0))
	uassert.Equal(t, int64(50), Percent(maxInt64/2, maxInt64-1))

	s := ProgressBarSVG(1, 4, 200, 12, "#123abc")
	uassert.True(t, strings.Contains(s, `width="50"`))
	uassert.True(t, strings.Contains(s, `fill="#123abc"`))
	s = ProgressBarSVG(1, 4, 200, 12, `"/><script>`)
	uassert.False(t, strings.Contains(s, "script"))
	img := ProgressBarImage("progress", 1, 2, 100, 10, "#000000")
	uassert.True(t, strings.HasPrefix(img, "![progress](data:image/svg+xml;base64,"))
}

func TestText(t *testing.T) {
	l, err := SplitList(" a, b ,c", 3)
	urequire.NoError(t, err)
	uassert.Equal(t, "b", l[1])
	_, err = SplitList("a,b,c,d", 3)
	uassert.ErrorIs(t, err, ErrListTooLong)
	_, err = SplitList("a,,c", 3)
	uassert.ErrorIs(t, err, ErrEmptyElement)
	_, err = SplitList("  ", 3)
	uassert.ErrorIs(t, err, ErrEmptyList)

	n, err := ParseAmount("42")
	urequire.NoError(t, err)
	uassert.Equal(t, int64(42), n)
	for _, bad := range []string{"", "0", "-1", "+1", "1.5", " 1", "9223372036854775808"} {
		_, err = ParseAmount(bad)
		uassert.Error(t, err, bad)
	}

	uassert.Equal(t, "1.5", FormatAmount(1500000, 6))
	uassert.Equal(t, "0.000001", FormatAmount(1, 6))
	uassert.Equal(t, "2", FormatAmount(2000000, 6))
	uassert.Equal(t, "-0.5", FormatAmount(-500000, 6))
	uassert.Equal(t, "42", FormatAmount(42, 0))

	uassert.Equal(t, `"a\"b\\c\n<x>\u0001"`, JSONString("a\"b\\c\n<x>\x01"))
}
