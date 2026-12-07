package sealedbid

// Regression tests for the findings of the portfolio audit of 2026-12-04
// (docs/PORTFOLIO_SECURITY_AUDIT_2026-12.md) that v2 fixed, carried into v3.
//
// v3: this is v2's file with three tests removed and two adapted. W3B1a and
// W3B1b call CommitHash with v3's signature (the sale id and the bidder) and
// assert v2's behaviour unchanged. Removed, because v3 changes exactly what
// they pinned: W3B1c (the hash format is v1's), and the W3B-2 and W3B-3 pins
// (a commitment still replayable across sales; pre-emption still refusing the
// author). Their v3 replacements — the v3 format pin, and the two findings
// asserted FIXED — are in sealedbid_zz_v3_2026_12_test.gno, which sorts after
// this file. W2D8 is v2's, unchanged.
//
// W3B-1 (wave 3) and W2D-8 (wave 2) were first written by independent
// reviewers as tests that FAILED on v1's bytes; here each asserts the fixed
// behaviour.
//
// This file sorts after sealedbid_test.gno, so the stateful suite runs first
// and its absolute assertions are undisturbed. Every test here uses its own
// parties and drains every ledger credit it creates.

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	auSeller = testutils.TestAddress("au12sbseller")
	auBidder = testutils.TestAddress("au12sbbidder")
	auRival  = testutils.TestAddress("au12sbrival")
	auCopier = testutils.TestAddress("au12sbcopier")
	auAnyone = testutils.TestAddress("au12sbanyone")
	auNext   = testutils.TestAddress("au12sbnext")
)

const (
	auSaltMsg   = "salt must be 16..128 bytes"
	auAmountMsg = "amount must be 1000..1000000000000ugnot"
	auNoMatch   = "amount and salt do not match the commitment"
)

func auUpper(a address) address { return address(strings.ToUpper(string(a))) }

// auHashRefusal returns CommitHash's panic message for (amount, salt) by
// `bidder` on sale `id`, or "" if it returned a digest. CommitHash is a
// non-crossing view, so a plain recover sees its panic.
func auHashRefusal(id int64, bidder address, amount int64, s string) (msg string) {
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

func auStr(r any) string {
	if r == nil {
		return ""
	}
	if s, ok := r.(string); ok {
		return s
	}
	return "non-string abort"
}

// auDrain pulls every credit this file's parties hold, re-seeding the realm
// first if a banker reset left it short, so the shared ledger is left as it
// was found.
func auDrain(cur realm) {
	for _, a := range []address{auSeller, auBidder, auRival, auCopier, auAnyone, auNext} {
		if ClaimableOf(a) == 0 {
			continue
		}
		if l := Sealed() + Revealed() + Liabilities(); l > Held() {
			testing.IssueCoins(Address(), ugnot(l-Held()))
		}
		claimAllAs(cur, a)
	}
}

// --- W3B-1: the realm's own helper must not emit an unopenable commitment ---

// W3B-1a, the auditor's scenario. v1's CommitHash hashed a 15-byte salt; Commit
// accepted the result; Reveal refused the salt before comparing the hash, and
// the deposit was liquidated to the seller at Close. v2's CommitHash refuses
// that salt with Reveal's own message, so the commitment is never produced. At
// the boundary (16 bytes) the same flow opens, wins and refunds the change.
func TestAudit202612_W3B1a_CommitHashRefusesTheSaltRevealRefuses(cur realm, t *testing.T) {
	b := begin(cur)
	shortSalt := "fifteen-bytes!!"
	if len(shortSalt) != MinSaltLen-1 {
		t.Fatalf("fixture: salt is %d bytes", len(shortSalt))
	}
	uassert.PanicsWithMessage(t, cur, auSaltMsg, func() { CommitHash(0, auBidder, 5_000, shortSalt) },
		"the realm's own helper must refuse a salt Reveal will refuse")

	// Positive control at the boundary: a 16-byte salt is hashed, committed,
	// opened and settled; nothing is forfeited.
	edgeSalt := shortSalt + "!"
	if len(edgeSalt) != MinSaltLen {
		t.Fatalf("fixture: boundary salt is %d bytes", len(edgeSalt))
	}
	id := createAs(cur, auSeller, "au12 boundary-salt lot", 0, MinCommitBlocks, MinRevealBlocks)
	c := CommitHash(id, auBidder, 5_000, edgeSalt)
	commitRawAs(cur, auBidder, id, 5_000, c)
	toReveal()
	testing.SetRealm(testing.NewUserRealm(auBidder))
	testing.SetOriginCaller(auBidder)
	testing.SetOriginSend(nil)
	uassert.NotAborts(t, cur, func() { Reveal(cross(cur), id, 5_000, edgeSalt) },
		"a commitment CommitHash produced must open")
	testing.SkipHeights(MinRevealBlocks)
	closeAs(cur, auAnyone, id)

	uassert.True(t, HasRevealed(id, auBidder))
	uassert.Equal(t, SaleSettled, Status(id))
	uassert.Equal(t, auBidder, Winner(id))
	// A lone opened bid wins at the MinBid floor; the rest is change.
	uassert.Equal(t, int64(5_000-MinBid), ClaimableOf(auBidder))
	uassert.Equal(t, int64(0), ForfeitedOf(id), "nothing of an honest bidder's deposit is forfeited")
	b.conserved(t, 0)
	auDrain(cur)
}

// W3B-1b. CommitHash refuses EXACTLY what Reveal refuses on (amount, salt)
// grounds: same rows, same message, same order. Each row is put to the real
// Reveal of a live commitment (escrowed at MaxBid, so the deposit ceiling
// never interferes) and to CommitHash. A row Reveal accepts reaches the hash
// comparison and fails it ("do not match"); CommitHash must then return a
// digest. A row Reveal refuses must be refused by CommitHash with the same
// message. The expected class of each row is asserted too, so the test cannot
// pass by both sides drifting together.
func TestAudit202612_W3B1b_CommitHashRefusesExactlyWhatRevealRefuses(cur realm, t *testing.T) {
	b := begin(cur)
	good := salt("au12-exact")
	id := createAs(cur, auSeller, "au12 exact-refusal lot", 0, MinCommitBlocks, MinRevealBlocks)
	commitAs(cur, auBidder, id, MaxBid, 500_000, "au12-exact")
	toReveal()

	rows := []struct {
		name   string
		amount int64
		salt   string
		want   string // Reveal's refusal, or auNoMatch when it accepts the pair
	}{
		{"empty salt", 500_001, "", auSaltMsg},
		{"salt one under", 500_001, strings.Repeat("s", MinSaltLen-1), auSaltMsg},
		{"salt at floor", 500_001, strings.Repeat("s", MinSaltLen), auNoMatch},
		{"salt at ceiling", 500_001, strings.Repeat("s", MaxSaltLen), auNoMatch},
		{"salt one over", 500_001, strings.Repeat("s", MaxSaltLen+1), auSaltMsg},
		{"negative amount", -1, good, auAmountMsg},
		{"zero amount", 0, good, auAmountMsg},
		{"amount one under", MinBid - 1, good, auAmountMsg},
		{"amount at floor", MinBid, good, auNoMatch},
		{"amount at ceiling", MaxBid, good, auNoMatch},
		{"amount one over", MaxBid + 1, good, auAmountMsg},
		{"both bad: salt is checked first", 0, "short", auSaltMsg},
	}
	for _, row := range rows {
		testing.SetRealm(testing.NewUserRealm(auBidder))
		testing.SetOriginCaller(auBidder)
		testing.SetOriginSend(nil)
		got := auStr(revive(func() { Reveal(cross(cur), id, row.amount, row.salt) }))
		if got != row.want {
			t.Errorf("%s: Reveal answered %q, want %q", row.name, got, row.want)
		}
		hashRefusal := auHashRefusal(id, auBidder, row.amount, row.salt)
		if got == auNoMatch {
			if hashRefusal != "" {
				t.Errorf("%s: Reveal accepts this pair but CommitHash refused it: %q", row.name, hashRefusal)
			}
		} else if hashRefusal != got {
			t.Errorf("%s: Reveal refused with %q but CommitHash answered %q", row.name, got, hashRefusal)
		}
	}
	uassert.False(t, HasRevealed(id, auBidder), "no row is the real opening")

	// The real opening still works, and the sale settles.
	revealAs(cur, auBidder, id, 500_000, "au12-exact")
	testing.SkipHeights(MinRevealBlocks)
	closeAs(cur, auAnyone, id)
	uassert.Equal(t, MaxBid-MinBid, ClaimableOf(auBidder))
	b.conserved(t, 0)
	auDrain(cur)
}

// --- W2D-8: admin setters taking an address ---

// The auditor's case: the uppercase spelling of a real address as successor
// and as fee recipient. v1 accepted both; the successor could never accept and
// the recipient could never withdraw. v2 refuses them, and also an invalid,
// an empty and this realm's own address, and still accepts a canonical one.
func TestAudit202612_W2D8_AdminSettersRefuseNonCanonicalAndSelf(cur realm, t *testing.T) {
	begin(cur) // the realm holds what it owes, so a WithdrawFees below can pay
	savedAdmin, savedPending, savedFR := admin, pendingAdmin, feeRecipient
	defer func() { admin, pendingAdmin, feeRecipient = savedAdmin, savedPending, savedFR }()
	up := auUpper(auNext)
	if !up.IsValid() || up == auNext {
		t.Fatalf("control: the uppercase spelling must pass IsValid and differ")
	}

	for _, bad := range []address{up, address("g1-not-an-address"), address("")} {
		testing.SetRealm(testing.NewUserRealm(admin))
		testing.SetOriginCaller(admin)
		testing.SetOriginSend(nil)
		uassert.AbortsWithMessage(t, cur, "successor must be a valid address, written in lowercase", func() {
			TransferAdmin(cross(cur), bad)
		})
		testing.SetRealm(testing.NewUserRealm(admin))
		testing.SetOriginCaller(admin)
		testing.SetOriginSend(nil)
		uassert.AbortsWithMessage(t, cur, "recipient must be a valid address, written in lowercase", func() {
			SetFeeRecipient(cross(cur), bad)
		})
	}
	testing.SetRealm(testing.NewUserRealm(admin))
	testing.SetOriginCaller(admin)
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "this realm cannot be the admin", func() {
		TransferAdmin(cross(cur), Address())
	})
	testing.SetRealm(testing.NewUserRealm(admin))
	testing.SetOriginCaller(admin)
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "this realm cannot be the fee recipient", func() {
		SetFeeRecipient(cross(cur), Address())
	})
	uassert.Equal(t, savedPending, PendingAdmin(), "a refused successor must not be staged")
	uassert.Equal(t, savedFR, FeeRecipient(), "a refused recipient must not be set")

	// Positive control: the canonical spelling is staged and can accept; the
	// canonical recipient is set and is the one WithdrawFees admits.
	testing.SetRealm(testing.NewUserRealm(admin))
	testing.SetOriginCaller(admin)
	testing.SetOriginSend(nil)
	TransferAdmin(cross(cur), auNext)
	testing.SetRealm(testing.NewUserRealm(auNext))
	testing.SetOriginCaller(auNext)
	testing.SetOriginSend(nil)
	uassert.NotAborts(t, cur, func() { AcceptAdmin(cross(cur)) }, "the nominated successor must be able to accept")
	uassert.Equal(t, auNext, Admin())

	testing.SetRealm(testing.NewUserRealm(auNext))
	testing.SetOriginCaller(auNext)
	testing.SetOriginSend(nil)
	SetFeeRecipient(cross(cur), auNext)
	uassert.Equal(t, auNext, FeeRecipient())
	testing.SetRealm(testing.NewUserRealm(auNext))
	testing.SetOriginCaller(auNext)
	testing.SetOriginSend(nil)
	r := revive(func() { WithdrawFees(cross(cur)) })
	// Past the recipient gate, the only refusal left is an empty pot.
	if msg, ok := r.(string); r != nil && (!ok || msg != "no fees accrued") {
		t.Errorf("the named fee recipient must pass the recipient gate; got: %v", r)
	}
}
