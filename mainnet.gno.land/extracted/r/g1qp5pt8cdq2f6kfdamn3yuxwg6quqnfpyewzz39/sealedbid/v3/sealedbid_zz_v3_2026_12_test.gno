package sealedbid

// Regression tests for v3: audit W3B-2 and W3B-3 (docs/PORTFOLIO_SECURITY_AUDIT_2026-12.md),
// which v2 carried as known limits and pinned as unchanged, asserted FIXED here.
//
//   - V3a (W3B-3): another bidder submitting the author's exact commitment
//     first does not block the author, and the copier cannot open it.
//   - V3b (W3B-2): a commitment made for one sale opens on no other sale —
//     not for a copier, and not for its own author.
//   - V3c: the v3 hash format, pinned against digests computed OUTSIDE the
//     realm (Python hashlib, from the documented preimage); a commitment
//     computed with the documented preimage commits and opens; one computed
//     in v1/v2's format does not.
//   - V3d: v2's W3B-1 range checks in CommitHash are unchanged — bounds,
//     messages and order — with the new bidder check ordered after them.
//   - V3e: CommitHash refuses a bidder no caller can ever be.
//
// V3a and V3b compute the author's commitment only through zzHash, so they can
// be run against v2's bytes by pointing zzHash at v2's two-argument CommitHash;
// they FAIL there, which is the point (DEPLOY_READINESS.md records the run).
//
// This file sorts after sealedbid_z_audit_2026_12_test.gno and
// sealedbid_test.gno, so the stateful suite runs first. Every test here uses
// its own parties and drains every ledger credit it creates.

import (
	"crypto/sha256"
	"encoding/hex"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	zzSeller = testutils.TestAddress("zz3sbseller")
	zzAuthor = testutils.TestAddress("zz3sbauthor")
	zzCopier = testutils.TestAddress("zz3sbcopier")
	zzAnyone = testutils.TestAddress("zz3sbanyone")
)

const (
	zzSaltMsg   = "salt must be 16..128 bytes"
	zzAmountMsg = "amount must be 1000..1000000000000ugnot"
	zzBidderMsg = "bidder must be a valid address, written in lowercase"
	zzNoMatch   = "amount and salt do not match the commitment"
)

// zzHash is the ONE place V3a and V3b compute a commitment, so the v2 run can
// swap it for v2's CommitHash(amount, salt).
func zzHash(id int64, bidder address, amount int64, s string) string {
	return CommitHash(id, bidder, amount, s)
}

// zzField and zzPreimage are the DOCUMENTED preimage, written out here
// without calling the realm's helpers.
func zzField(s string) string { return itoa(int64(len(s))) + ":" + s }

func zzDocumented(id int64, bidder address, amount int64, s string) string {
	pre := zzField(RealmPath) + zzField(itoa(id)) + zzField(string(bidder)) +
		zzField(itoa(amount)) + zzField(s)
	sum := sha256.Sum256([]byte(pre))
	return hex.EncodeToString(sum[:])
}

// zzV2Format is v1/v2's commitment: field(amount) field(salt), no binding.
func zzV2Format(amount int64, s string) string {
	pre := zzField(itoa(amount)) + zzField(s)
	sum := sha256.Sum256([]byte(pre))
	return hex.EncodeToString(sum[:])
}

func zzHashRefusal(id int64, bidder address, amount int64, s string) (msg string) {
	defer func() {
		if r := recover(); r != nil {
			if str, ok := r.(string); ok {
				msg = str
			} else {
				msg = "non-string panic"
			}
		}
	}()
	CommitHash(id, bidder, amount, s)
	return ""
}

func zzDrain(cur realm) {
	for _, a := range []address{zzSeller, zzAuthor, zzCopier, zzAnyone} {
		if ClaimableOf(a) == 0 {
			continue
		}
		if l := Sealed() + Revealed() + Liabilities(); l > Held() {
			testing.IssueCoins(Address(), ugnot(l-Held()))
		}
		claimAllAs(cur, a)
	}
}

// --- V3a: W3B-3, pre-emption ---

// The copier sees the author's commitment string first — in a pending or a
// failed transaction — and submits it on the same sale before the author's
// Commit lands. In v2 the author was then refused ("that commitment is
// already present on this sale"). In v3 the author's Commit lands, the copier
// cannot open the copy even with the author's published (amount, salt), and
// the copier's deposit forfeits to the seller at Close.
func TestV3a_CopiedCommitmentNeitherBlocksTheAuthorNorOpensForTheCopier(cur realm, t *testing.T) {
	b := begin(cur)
	id := createAs(cur, zzSeller, "zz3 preempt lot", 0, MinCommitBlocks, MinRevealBlocks)
	h := zzHash(id, zzAuthor, 80_000, salt("zz3-preempt"))
	// The copy lands first, escrowed at the author's own deposit so that the
	// copier's Reveal below reaches the hash comparison rather than stopping
	// at the deposit ceiling.
	commitRawAs(cur, zzCopier, id, 100_000, h)

	testing.SetRealm(testing.NewUserRealm(zzAuthor))
	testing.SetOriginCaller(zzAuthor)
	testing.SetOriginSend(ugnot(100_000))
	testing.IssueCoins(Address(), ugnot(100_000)) // the -send lands before the body runs
	uassert.NotAborts(t, cur, func() { Commit(cross(cur), id, h) },
		"W3B-3: a copy submitted first must not refuse the author")
	uassert.Equal(t, h, CommitmentOf(id, zzAuthor))
	uassert.Equal(t, h, CommitmentOf(id, zzCopier))
	uassert.Equal(t, int64(2), BidsOn(id))
	b.conserved(t, 0)

	toReveal()
	// The author opens first, so the copier holds the author's exact amount
	// and salt — the strongest position a copier can be in — and still fails.
	revealAs(cur, zzAuthor, id, 80_000, "zz3-preempt")
	testing.SetRealm(testing.NewUserRealm(zzCopier))
	testing.SetOriginCaller(zzCopier)
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, zzNoMatch, func() {
		Reveal(cross(cur), id, 80_000, salt("zz3-preempt"))
	}, "W3B-3: the copier must not be able to open the author's commitment")
	uassert.True(t, HasRevealed(id, zzAuthor))
	uassert.False(t, HasRevealed(id, zzCopier))

	testing.SkipHeights(MinRevealBlocks)
	closeAs(cur, zzAnyone, id)
	uassert.Equal(t, SaleSettled, Status(id))
	uassert.Equal(t, zzAuthor, Winner(id))
	// A lone opened bid pays the MinBid floor; the rest is change.
	uassert.Equal(t, MinBid, Price(id))
	uassert.Equal(t, int64(100_000-MinBid), ClaimableOf(zzAuthor))
	// The copy was an unopened commitment: its deposit went to the seller,
	// fee-free, and the copier is owed nothing.
	uassert.Equal(t, int64(100_000), ForfeitedOf(id))
	uassert.Equal(t, int64(0), ClaimableOf(zzCopier))
	uassert.Equal(t, 100_000+MinBid-FeesAccrued(), ClaimableOf(zzSeller))
	b.conserved(t, 0)
	zzDrain(cur)
}

// --- V3b: W3B-2, cross-sale replay ---

// The author commits on sale A. A copier puts the same string on sale B (v2's
// W3B-2: once the author revealed on A, the copier opened on B and held an
// option on someone else's bid). The author also carries the same string over
// to sale C. After the author opens on A, neither can open the string on B or
// C. B and C reveal later than A, so the author's opening is public first.
func TestV3b_CommitmentForOneSaleOpensOnNoOther(cur realm, t *testing.T) {
	b := begin(cur)
	// A: commit [h, h+10), reveal [h+10, h+30). B, C: commit [h, h+15), reveal [h+15, h+35).
	idA := createAs(cur, zzSeller, "zz3 lot A", 0, MinCommitBlocks, MinRevealBlocks)
	idB := createAs(cur, zzSeller, "zz3 lot B", 0, MinCommitBlocks+5, MinRevealBlocks)
	idC := createAs(cur, zzSeller, "zz3 lot C", 0, MinCommitBlocks+5, MinRevealBlocks)
	hA := zzHash(idA, zzAuthor, 50_000, salt("zz3-replay"))
	commitRawAs(cur, zzAuthor, idA, 50_000, hA)
	commitRawAs(cur, zzCopier, idB, 60_000, hA) // the copy onto another sale
	commitRawAs(cur, zzAuthor, idC, 50_000, hA) // the author's own carry-over
	b.conserved(t, 0)

	toReveal()
	revealAs(cur, zzAuthor, idA, 50_000, "zz3-replay")
	testing.SkipHeights(5)

	testing.SetRealm(testing.NewUserRealm(zzCopier))
	testing.SetOriginCaller(zzCopier)
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, zzNoMatch, func() {
		Reveal(cross(cur), idB, 50_000, salt("zz3-replay"))
	}, "W3B-2: a copy on another sale must not open for the copier")
	testing.SetRealm(testing.NewUserRealm(zzAuthor))
	testing.SetOriginCaller(zzAuthor)
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, zzNoMatch, func() {
		Reveal(cross(cur), idC, 50_000, salt("zz3-replay"))
	}, "a commitment made for sale A must not open on sale C, even for its author")
	uassert.False(t, HasRevealed(idB, zzCopier))
	uassert.False(t, HasRevealed(idC, zzAuthor))

	testing.SkipHeights(MinRevealBlocks)
	closeAs(cur, zzAnyone, idA)
	closeAs(cur, zzAnyone, idB)
	closeAs(cur, zzAnyone, idC)
	uassert.Equal(t, SaleSettled, Status(idA))
	uassert.Equal(t, zzAuthor, Winner(idA))
	uassert.Equal(t, SaleUnsold, Status(idB))
	uassert.Equal(t, int64(60_000), ForfeitedOf(idB))
	uassert.Equal(t, SaleUnsold, Status(idC))
	uassert.Equal(t, int64(50_000), ForfeitedOf(idC))
	b.conserved(t, 0)
	zzDrain(cur)
}

// --- V3c: the v3 hash format ---

// The digests below were computed OUTSIDE the realm, by Python hashlib, from
// the documented preimage
//
//	field(RealmPath) field(itoa(saleID)) field(bidder) field(itoa(amount)) field(salt)
//	field(x) = itoa(len(x)) ":" x
//
// with RealmPath = "gno.land/r/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/sealedbid/v3".
// No bidder below is this realm's namespace address, so the namespace rewriter
// that generates a mainnet twin changes only RealmPath here — and therefore
// every digest: a twin's copy of this test needs digests recomputed for its own
// RealmPath. The last two rows differ from the first only in the bidder and only in the
// sale. A commitment computed with the documented preimage (here, without the
// realm's helper) commits and opens; the same bid in v1/v2's format does not.
func TestV3c_HashFormatPin(cur realm, t *testing.T) {
	b := begin(cur)
	uassert.Equal(t, "gno.land/r/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/sealedbid/v3", RealmPath)
	vectors := []struct {
		id     int64
		bidder address
		amount int64
		salt   string
		digest string
	}{
		{0, address("g184dtrgrg4euyreqn0a60azx00n9h6w57fakc9u"), 5_000, "sealedbid-salt-x",
			"c525e4eff9d549665f7e311cebe2414e18a3a0741d5cdfc951dca9806036abf4"},
		{7, address("g19tv9thaymj70zy0p285uh47rneqt90wep9lqt5"), MinBid, "0123456789abcdef",
			"d9806725d4e74b4e4621fc089ed9cb93ce70b82d312a19c2cfda42d83d1996b3"},
		{123456789012, address("g1hgy00929jus5yanz6jnyq056885z9fpqd3t68m"), MaxBid, strings.Repeat("s", MaxSaltLen),
			"b8419db09393e2530490fcb6f6adddcacc92368f1930941f33c00e3b19c186bc"},
		{0, address("g19tv9thaymj70zy0p285uh47rneqt90wep9lqt5"), 5_000, "sealedbid-salt-x",
			"cba5ccd14aaeb397304d9637be86ea92ee016f9a946f3d48ad1d9b2c6033db9c"},
		{1, address("g184dtrgrg4euyreqn0a60azx00n9h6w57fakc9u"), 5_000, "sealedbid-salt-x",
			"8d3d4941cc950587df2ae16dca3220c014a1ee6d8ac0dbc9e79b6b04348b3256"},
	}
	// The gnoland-1 twin: the namespace rewriter turns RealmPath into the
	// mainnet path, so the same five vectors there hash to the digests below,
	// computed independently from the documented preimage over the mainnet path
	// (pre-deploy review SF1). The table is selected by sha256(RealmPath), not
	// by an address literal: an address of the target namespace in this file
	// would make the rewrite irreversible, and namespace_tree refuses that.
	pathSum := sha256.Sum256([]byte(RealmPath))
	switch hex.EncodeToString(pathSum[:]) {
	case "194f6b965f4158d75a579cdfe48adea6bd5306db6bde68445cdbb843557fe311": // the onyx-1 path: the table above
	case "87b8d2be965fee82be566b3a1e454f772073f31ca5a48f866d1db416e6026a6f": // the gnoland-1 path

		mainnet := []string{
			"ce56162be9c429121aeaf52c7846e20683fd2606f3fe2d72ec85a7a92ee5c19a",
			"fdaebb5f58d6e277ddd04796d9d18839e70597474dcdcbfe826e44f3e41e3102",
			"0f1875aec40b3473edb6bd1d1e4154a3e63a6fb885a65330b2dd36e9c2b0ab5a",
			"f41b998b60199924a17d27f6122eb25b0620fbb4bdcde79158edcb186f2120e2",
			"3cff1cdfc59995e30f2d88d882f9f2ea5d76bb130b0c37e59322ab1408daad4e",
		}
		for i := range vectors {
			vectors[i].digest = mainnet[i]
		}
	default:
		t.Fatalf("no digest table for RealmPath %q", RealmPath)
	}
	for _, v := range vectors {
		uassert.Equal(t, v.digest, CommitHash(v.id, v.bidder, v.amount, v.salt))
		uassert.Equal(t, v.digest, zzDocumented(v.id, v.bidder, v.amount, v.salt), "the documented preimage")
	}
	// The same (amount, salt) in v1/v2's format is a different string (v2's
	// own pinned digest for row 0), so no v1/v2 commitment is a v3 one.
	uassert.Equal(t, "c42a3f8bd44b7a140866b13caa45278fec19222fe56327a18749198e7ec3e891",
		zzV2Format(5_000, "sealedbid-salt-x"))

	id := createAs(cur, zzSeller, "zz3 external-hash lot", 0, MinCommitBlocks, MinRevealBlocks)
	commitRawAs(cur, zzAuthor, id, 5_000, zzDocumented(id, zzAuthor, 5_000, "sealedbid-salt-x"))
	commitRawAs(cur, zzCopier, id, 5_000, zzV2Format(5_000, "sealedbid-salt-y"))
	toReveal()
	testing.SetRealm(testing.NewUserRealm(zzAuthor))
	testing.SetOriginCaller(zzAuthor)
	testing.SetOriginSend(nil)
	uassert.NotAborts(t, cur, func() { Reveal(cross(cur), id, 5_000, "sealedbid-salt-x") },
		"a commitment computed outside the realm from the documented preimage opens")
	testing.SetRealm(testing.NewUserRealm(zzCopier))
	testing.SetOriginCaller(zzCopier)
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, zzNoMatch, func() {
		Reveal(cross(cur), id, 5_000, "sealedbid-salt-y")
	}, "a commitment in v1/v2's format does not open on v3")
	testing.SkipHeights(MinRevealBlocks)
	closeAs(cur, zzAnyone, id)
	uassert.True(t, HasRevealed(id, zzAuthor))
	uassert.Equal(t, int64(5_000), ForfeitedOf(id))
	b.conserved(t, 0)
	zzDrain(cur)
}

// --- V3d: W3B-1's range checks, unchanged ---

// v2's W3B-1 fix is carried verbatim: CommitHash refuses the salt lengths and
// amounts Reveal refuses, with Reveal's messages, salt first. v3's new bidder
// check comes AFTER both, so no row of v2's table answers differently. (The
// row-by-row agreement with the real Reveal is TestAudit202612_W3B1b.)
func TestV3d_W3B1RangeChecksUnchanged(t *testing.T) {
	uassert.Equal(t, 16, MinSaltLen)
	uassert.Equal(t, 128, MaxSaltLen)
	uassert.Equal(t, int64(1_000), MinBid)
	uassert.Equal(t, int64(1_000_000_000_000), MaxBid)
	good := salt("zz3-range")
	rows := []struct {
		name   string
		bidder address
		amount int64
		salt   string
		want   string
	}{
		{"salt one under", zzAuthor, 5_000, strings.Repeat("s", MinSaltLen-1), zzSaltMsg},
		{"salt at floor", zzAuthor, 5_000, strings.Repeat("s", MinSaltLen), ""},
		{"salt at ceiling", zzAuthor, 5_000, strings.Repeat("s", MaxSaltLen), ""},
		{"salt one over", zzAuthor, 5_000, strings.Repeat("s", MaxSaltLen+1), zzSaltMsg},
		{"empty salt", zzAuthor, 5_000, "", zzSaltMsg},
		{"amount one under", zzAuthor, MinBid - 1, good, zzAmountMsg},
		{"amount at floor", zzAuthor, MinBid, good, ""},
		{"amount at ceiling", zzAuthor, MaxBid, good, ""},
		{"amount one over", zzAuthor, MaxBid + 1, good, zzAmountMsg},
		{"negative amount", zzAuthor, -1, good, zzAmountMsg},
		{"salt before amount", zzAuthor, 0, "short", zzSaltMsg},
		{"salt before bidder", address(""), 5_000, "short", zzSaltMsg},
		{"amount before bidder", address(""), 0, good, zzAmountMsg},
		{"bidder last", address(""), 5_000, good, zzBidderMsg},
	}
	for _, row := range rows {
		if got := zzHashRefusal(0, row.bidder, row.amount, row.salt); got != row.want {
			t.Errorf("%s: CommitHash answered %q, want %q", row.name, got, row.want)
		}
	}
}

// --- V3e: a bidder no caller can be ---

// Reveal recomputes the commitment with the caller's address, which is always
// a valid lowercase bech32 string. A commitment computed for any other
// spelling could never be opened, so — the W3B-1 rule applied to the new
// argument — the realm's own helper refuses it rather than emit it.
func TestV3e_CommitHashRefusesANonCanonicalBidder(t *testing.T) {
	up := address(strings.ToUpper(string(zzAuthor)))
	if !up.IsValid() || up == zzAuthor {
		t.Fatalf("control: the uppercase spelling must pass IsValid and differ")
	}
	for _, bad := range []address{up, address("g1-not-an-address"), address("")} {
		uassert.Equal(t, zzBidderMsg, zzHashRefusal(0, bad, 5_000, salt("zz3-bidder")))
	}
	uassert.Equal(t, "", zzHashRefusal(0, zzAuthor, 5_000, salt("zz3-bidder")))
	uassert.Equal(t, zzDocumented(0, zzAuthor, 5_000, salt("zz3-bidder")),
		CommitHash(0, zzAuthor, 5_000, salt("zz3-bidder")))
}
