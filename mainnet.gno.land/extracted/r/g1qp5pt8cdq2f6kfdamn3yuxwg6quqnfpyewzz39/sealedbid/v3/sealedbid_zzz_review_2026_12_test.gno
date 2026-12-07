package sealedbid

// Independent pre-deploy review tests for v3 (reviewer-added; not product code).

import (
	"chain"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	rvSeller = testutils.TestAddress("rvseller")
	rvAuthor = testutils.TestAddress("rvauthor")
	rvB1     = testutils.TestAddress("rvb1")
	rvB2     = testutils.TestAddress("rvb2")
	rvB3     = testutils.TestAddress("rvb3")
	rvAnyone = testutils.TestAddress("rvanyone")
)

// rvField / rvHash: an independent transcription of the documented preimage,
// using strconv directly rather than the realm's itoa/field.
func rvField(s string) string { return strconv.Itoa(len(s)) + ":" + s }

func rvPre(id int64, bidder string, amount int64, s string) string {
	return rvField(RealmPath) + rvField(strconv.FormatInt(id, 10)) + rvField(bidder) +
		rvField(strconv.FormatInt(amount, 10)) + rvField(s)
}

func rvHash(id int64, bidder address, amount int64, s string) string {
	sum := sha256.Sum256([]byte(rvPre(id, string(bidder), amount, s)))
	return hex.EncodeToString(sum[:])
}

// rvDecode parses a preimage back into its fields. ok is false unless the
// bytes are exactly n well-formed length-prefixed fields with no trailing data.
func rvDecode(pre string, n int) (fields []string, ok bool) {
	i := 0
	for k := 0; k < n; k++ {
		j := i
		for j < len(pre) && pre[j] >= '0' && pre[j] <= '9' {
			j++
		}
		if j == i || j >= len(pre) || pre[j] != ':' {
			return nil, false
		}
		l, err := strconv.Atoi(pre[i:j])
		if err != nil || l < 0 || j+1+l > len(pre) {
			return nil, false
		}
		fields = append(fields, pre[j+1:j+1+l])
		i = j + 1 + l
	}
	return fields, i == len(pre)
}

func rvDrain(cur realm, who []address) {
	for _, a := range who {
		if ClaimableOf(a) == 0 {
			continue
		}
		if l := Sealed() + Revealed() + Liabilities(); l > Held() {
			testing.IssueCoins(Address(), ugnot(l-Held()))
		}
		claimAllAs(cur, a)
	}
}

// (e)/(b) The domain tag must BE this realm's path. TestV3c compares the
// constant with a literal, which the namespace rewriter rewrites on both
// sides, so it cannot catch a stale or wrong constant in a twin or a future
// successor. This asserts the derivation.
func TestReview_RealmPathIsTheRealmsOwnPath(cur realm, t *testing.T) {
	uassert.Equal(t, cur.PkgPath(), RealmPath, "RealmPath must equal the realm's runtime pkgpath")
	uassert.Equal(t, cur.Address(), chain.PackageAddress(RealmPath))
	uassert.Equal(t, 64, len(RealmPath))
}

// (b) Brute check over edge-case tuples: every preimage the realm hashes is
// exactly sha256-input of the documented encoding, decodes back to its own
// tuple, and no two distinct tuples share a preimage or a digest. Also: no v3
// preimage equals a v1/v2-format preimage.
func TestReview_PreimageIsUniquelyDecodableOverEdgeCases(t *testing.T) {
	ids := []int64{0, 1, 9, 10, 11, 99, 100, 1000000, 123456789012, 9223372036854775807, -1}
	bidders := []address{rvAuthor, rvB1}
	amounts := []int64{MinBid, 1001, 10000, 10001, 100000, MaxBid}
	salts := []string{
		"0000000000000000",            // all digits, MinSaltLen
		"00000000000000000",           // one longer
		"16:0000000000000000",         // looks like a field
		"1:0" + "40:" + "aaaaaaaaaaa", // field-shaped junk
		"::::::::::::::::",            // separators only
		"éééééééé",                    // 8 runes, 16 bytes (UTF-8)
		"\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00",
		"\xff\xfe\xfd\xfc\xfb\xfa\xf9\xf8\xf7\xf6\xf5\xf4\xf3\xf2\xf1\xf0", // invalid UTF-8
		"64:" + RealmPath[:13], // starts like the domain field
		strings.Repeat("9", MaxSaltLen),
	}
	seenPre := map[string]string{}
	seenDig := map[string]string{}
	n := 0
	for _, id := range ids {
		for _, bd := range bidders {
			for _, am := range amounts {
				for _, s := range salts {
					key := strconv.FormatInt(id, 10) + "|" + string(bd) + "|" + strconv.FormatInt(am, 10) + "|" + hex.EncodeToString([]byte(s))
					// The realm's own encoding, via its own helpers:
					pre := field(RealmPath) + field(itoa(id)) + field(bd.String()) + field(itoa(am)) + field(s)
					if pre != rvPre(id, string(bd), am, s) {
						t.Fatalf("%s: realm encoding differs from the documented one", key)
					}
					sum := sha256.Sum256([]byte(pre))
					dig := hex.EncodeToString(sum[:])
					if got := CommitHash(id, bd, am, s); got != dig {
						t.Fatalf("%s: CommitHash %s != sha256(documented preimage) %s", key, got, dig)
					}
					f, ok := rvDecode(pre, 5)
					if !ok || f[0] != RealmPath || f[1] != itoa(id) || f[2] != string(bd) || f[3] != itoa(am) || f[4] != s {
						t.Fatalf("%s: preimage does not decode back to its own tuple", key)
					}
					if prev, dup := seenPre[pre]; dup {
						t.Fatalf("preimage collision: %s and %s", prev, key)
					}
					if prev, dup := seenDig[dig]; dup {
						t.Fatalf("digest collision: %s and %s", prev, key)
					}
					seenPre[pre] = key
					seenDig[dig] = key
					// v1/v2 format can never equal a v3 preimage: v2's first
					// field is all digits, v3's first field is RealmPath.
					v2pre := field(itoa(am)) + field(s)
					if v2pre == pre {
						t.Fatalf("%s: v2-format preimage equals the v3 one", key)
					}
					n++
				}
			}
		}
	}
	uassert.Equal(t, len(ids)*len(bidders)*len(amounts)*len(salts), n)
	uassert.Equal(t, n, len(seenPre))
	uassert.Equal(t, n, len(seenDig))
	// A UTF-8 salt is measured in BYTES: 8 runes, 16 bytes, accepted.
	uassert.Equal(t, 16, len("éééééééé"))
}

// (c) Reveal recomputes exactly what an off-chain client computes from the
// documented preimage, for several bidders and a multi-digit sale id; and a
// ROTATED copy (every bidder submits the string computed for the next one)
// opens for nobody, settles Unsold, and forfeits everything to the seller.
func TestReview_ExternalCommitmentsOpenAndRotatedCopiesOpenForNobody(cur realm, t *testing.T) {
	b := begin(cur)
	who := []address{rvB1, rvB2, rvB3}
	amts := []int64{70_000, 50_000, 30_000}
	// Burn sale ids until the id has at least two digits (the suite has
	// usually done that already).
	own := createAs(cur, rvSeller, "rv own lot", 0, MinCommitBlocks, MinRevealBlocks)
	for own < 10 {
		own = createAs(cur, rvSeller, "rv own lot", 0, MinCommitBlocks, MinRevealBlocks)
	}
	rot := createAs(cur, rvSeller, "rv rotated lot", 0, MinCommitBlocks, MinRevealBlocks)
	for i, w := range who {
		commitRawAs(cur, w, own, 100_000, rvHash(own, w, amts[i], salt("rv-own")))
		next := who[(i+1)%len(who)]
		commitRawAs(cur, w, rot, 100_000, rvHash(rot, next, amts[(i+1)%len(who)], salt("rv-rot")))
	}
	b.conserved(t, 0)
	toReveal()
	for i, w := range who {
		testing.SetRealm(testing.NewUserRealm(w))
		testing.SetOriginCaller(w)
		testing.SetOriginSend(nil)
		uassert.NotAborts(t, cur, func() { Reveal(cross(cur), own, amts[i], salt("rv-own")) })
		// The copier holds the exact (amount, salt) of the string it copied.
		j := (i + 1) % len(who)
		uassert.AbortsWithMessage(t, cur, "amount and salt do not match the commitment", func() {
			Reveal(cross(cur), rot, amts[j], salt("rv-rot"))
		})
	}
	testing.SkipHeights(MinRevealBlocks)
	closeAs(cur, rvAnyone, own)
	closeAs(cur, rvAnyone, rot)
	uassert.Equal(t, SaleSettled, Status(own))
	uassert.Equal(t, rvB1, Winner(own))
	uassert.Equal(t, int64(50_000), Price(own)) // second price, untouched by anything
	uassert.Equal(t, SaleUnsold, Status(rot))
	uassert.Equal(t, int64(300_000), ForfeitedOf(rot))
	b.conserved(t, 0)
	rvDrain(cur, []address{rvSeller, rvB1, rvB2, rvB3, rvAnyone})
}

// (a) Copies of the author's string fill 24 of 25 slots ahead of the author:
// the author still commits as the 25th, the 26th is refused by the
// pre-existing cap, the author wins at the floor, and the copiers' deposits
// all forfeit. A copier pays its whole deposit for nothing; v2's dust-reveal
// squatter (refunded in full) remains the cheaper slot attack, unchanged.
func TestReview_CopiesFillingTheSaleNeverRefuseTheAuthor(cur realm, t *testing.T) {
	b := begin(cur)
	id := createAs(cur, rvSeller, "rv cap lot", 0, MinCommitBlocks, MinRevealBlocks)
	h := CommitHash(id, rvAuthor, 40_000, salt("rv-cap"))
	for i := 0; i < MaxBiddersPerSale-1; i++ {
		commitRawAs(cur, testutils.TestAddress("rvsybil"+strconv.Itoa(i)), id, MinBid, h)
	}
	testing.SetRealm(testing.NewUserRealm(rvAuthor))
	testing.SetOriginCaller(rvAuthor)
	testing.SetOriginSend(ugnot(40_000))
	testing.IssueCoins(Address(), ugnot(40_000))
	uassert.NotAborts(t, cur, func() { Commit(cross(cur), id, h) })
	testing.SetRealm(testing.NewUserRealm(rvAnyone))
	testing.SetOriginCaller(rvAnyone)
	testing.SetOriginSend(ugnot(MinBid))
	testing.IssueCoins(Address(), ugnot(MinBid))
	uassert.AbortsWithMessage(t, cur, "per-sale bidder limit reached", func() { Commit(cross(cur), id, h) })
	b.conserved(t, MinBid) // the refused send was issued before the call
	toReveal()
	revealAs(cur, rvAuthor, id, 40_000, "rv-cap")
	testing.SkipHeights(MinRevealBlocks)
	closeAs(cur, rvAnyone, id)
	uassert.Equal(t, rvAuthor, Winner(id))
	uassert.Equal(t, MinBid, Price(id))
	uassert.Equal(t, int64(MaxBiddersPerSale-1)*MinBid, ForfeitedOf(id))
	b.conserved(t, MinBid)
	rvDrain(cur, []address{rvSeller, rvAuthor, rvAnyone})
}

// NOTE evidence: CommitHash refuses a bidder no caller can be (W3B-1's rule
// applied to the new argument) but still emits a digest for a sale id no sale
// can have.
func TestReview_CommitHashAcceptsANegativeSaleID(cur realm, t *testing.T) {
	uassert.NotPanics(t, cur, func() { CommitHash(-1, rvAuthor, 5_000, salt("rv-neg")) })
	uassert.Equal(t, rvHash(-1, rvAuthor, 5_000, salt("rv-neg")), CommitHash(-1, rvAuthor, 5_000, salt("rv-neg")))
}
