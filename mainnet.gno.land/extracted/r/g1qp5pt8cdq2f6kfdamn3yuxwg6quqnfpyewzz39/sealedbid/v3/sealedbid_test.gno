package sealedbid

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	testAdmin = testutils.TestAddress("sbadmin")
	sam       = testutils.TestAddress("sbsam")   // a seller
	alice     = testutils.TestAddress("sbalice") // a bidder
	bob       = testutils.TestAddress("sbbob")   // a bidder
	dave      = testutils.TestAddress("sbdave")  // a bidder
	carol     = testutils.TestAddress("sbcarol") // a third party / outsider
)

// Harness facts, carried from the sibling suites: init runs with an empty
// origin context; the banker resets between tests while realm globals persist
// (nextID, sales, the ledger AND both held buckets), so conservation is
// asserted in DELTA form after re-seeding the carried
// Held = sealed + revealed + Liabilities; testing.SetRealm arms only the frame
// that calls it; testing.SkipHeights WIPES the origin/realm context, so every
// call after it re-arms.
func init() {
	admin = testAdmin
	feeRecipient = testAdmin
	self = chain.PackageAddress("gno.land/r/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/sealedbid/v3")
}

type baseline struct{ held, sealed, revealed, users, fees int64 }

// begin re-seeds the realm's coins to the invariant
// Held == sealed + revealed + Liabilities (the banker reset to 0 between
// tests, but both buckets and the ledger persist), DRAINS every claimable
// balance and the fee pot, then snapshots.
//
// The drain is not tidiness. Every settlement assertion in this suite is an
// ABSOLUTE ClaimableOf / FeesAccrued figure, and the ledger persists across
// tests, so those figures were absolute only by accident of ordering: a test
// inserted upstream that credits an actor and does not claim it silently
// shifts every downstream expectation. Measured — TestPartialClaim read
// 900,000 where it expected 300,000 once the suite grew past it. Draining
// here makes the absolutes absolute by construction.
//
// It takes `cur` because ClaimAll and WithdrawFees are crossing functions and
// testing.SetRealm arms only the frame that calls it: a plain helper that
// arms and returns is inert. (Measured too — an `armAs(who)` helper left
// every admin call reading the stale origin caller.)
func begin(cur realm) baseline {
	if want := Sealed() + Revealed() + Liabilities(); want > 0 {
		testing.IssueCoins(Address(), ugnot(want))
	}
	for _, who := range []address{sam, alice, bob, dave, carol, testAdmin} {
		if ClaimableOf(who) == 0 {
			continue
		}
		testing.SetRealm(testing.NewUserRealm(who))
		testing.SetOriginCaller(who)
		testing.SetOriginSend(nil)
		ClaimAll(cross(cur))
	}
	if FeesAccrued() > 0 {
		recip := FeeRecipient()
		testing.SetRealm(testing.NewUserRealm(recip))
		testing.SetOriginCaller(recip)
		testing.SetOriginSend(nil)
		WithdrawFees(cross(cur))
	}
	return snap()
}

func snap() baseline {
	return baseline{
		held:     Held(),
		sealed:   Sealed(),
		revealed: Revealed(),
		users:    ledger.UsersTotal(),
		fees:     FeesAccrued(),
	}
}

// conserved asserts ΔHeld == ΔSealed + ΔRevealed + ΔUsers + ΔFees +
// extraSurplus and the ledger identity Liabilities == Users + Fees.
func (b baseline) conserved(t *testing.T, extraSurplus int64) {
	t.Helper()
	dH := Held() - b.held
	dS := Sealed() - b.sealed
	dR := Revealed() - b.revealed
	dU := ledger.UsersTotal() - b.users
	dF := FeesAccrued() - b.fees
	if dH != dS+dR+dU+dF+extraSurplus {
		t.Fatalf("conservation violated: ΔH=%d ΔS=%d ΔR=%d ΔU=%d ΔF=%d ΔSurplus=%d",
			dH, dS, dR, dU, dF, extraSurplus)
	}
	if Liabilities() != ledger.UsersTotal()+FeesAccrued() {
		t.Fatalf("Liabilities() = %d, want U+F", Liabilities())
	}
}

func coinsOf(a address) int64   { return banker.NewReadonlyBanker().GetCoin(a, Denom) }
func ugnot(n int64) chain.Coins { return chain.NewCoins(chain.NewCoin(Denom, n)) }

// salt builds a salt of at least MinSaltLen bytes. The prefix is 15 bytes, so
// any non-empty tag clears the floor.
func salt(tag string) string { return "sealedbid-salt-" + tag }

// createAs opens a sale with minDeposit left at 0 -- "no preference", resolved
// by the realm to the max(MinBid, reserve) floor. That is deliberately the
// WEAKEST setting: most of this suite is about the auction mechanism rather
// than the entry price, and a helper that quietly picked a strong deposit
// would hide the floor from every test that did not ask about it. Use
// createDepAs to set one explicitly.
func createAs(cur realm, seller address, lot string, reserve, commitBlocks, revealBlocks int64) int64 {
	testing.SetRealm(testing.NewUserRealm(seller))
	testing.SetOriginCaller(seller)
	testing.SetOriginSend(nil)
	return CreateSale(cross(cur), lot, reserve, 0, commitBlocks, revealBlocks)
}

// createDepAs is createAs with an explicit per-sale entry price (audit Y1).
func createDepAs(cur realm, seller address, lot string, reserve, minDeposit, commitBlocks, revealBlocks int64) int64 {
	testing.SetRealm(testing.NewUserRealm(seller))
	testing.SetOriginCaller(seller)
	testing.SetOriginSend(nil)
	return CreateSale(cross(cur), lot, reserve, minDeposit, commitBlocks, revealBlocks)
}

// commitAs escrows `deposit` behind a sealed bid of `amount` under `tag`'s
// salt (chain-faithful: staged envelope AND coins landed on the realm, as a
// -send does before the body runs).
func commitAs(cur realm, bidder address, id, deposit, amount int64, tag string) {
	testing.SetRealm(testing.NewUserRealm(bidder))
	testing.SetOriginCaller(bidder)
	testing.SetOriginSend(ugnot(deposit))
	testing.IssueCoins(Address(), ugnot(deposit))
	Commit(cross(cur), id, CommitHash(id, bidder, amount, salt(tag)))
}

// commitRawAs escrows a deposit behind a caller-supplied commitment string.
func commitRawAs(cur realm, bidder address, id, deposit int64, commitment string) {
	testing.SetRealm(testing.NewUserRealm(bidder))
	testing.SetOriginCaller(bidder)
	testing.SetOriginSend(ugnot(deposit))
	testing.IssueCoins(Address(), ugnot(deposit))
	Commit(cross(cur), id, commitment)
}

func revealAs(cur realm, bidder address, id, amount int64, tag string) {
	testing.SetRealm(testing.NewUserRealm(bidder))
	testing.SetOriginCaller(bidder)
	testing.SetOriginSend(nil)
	Reveal(cross(cur), id, amount, salt(tag))
}

func closeAs(cur realm, who address, id int64) {
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginCaller(who)
	testing.SetOriginSend(nil)
	Close(cross(cur), id)
}

func claimAllAs(cur realm, who address) {
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginCaller(who)
	testing.SetOriginSend(nil)
	ClaimAll(cross(cur))
}

// toReveal advances past the commit window of a sale created this block.
func toReveal() { testing.SkipHeights(MinCommitBlocks) }

// toClose advances past the reveal window of a sale created this block.
func toClose() { testing.SkipHeights(MinCommitBlocks + MinRevealBlocks) }

// --- the commitment scheme ---

// The length prefix is the whole defence against a concatenation collision. A
// naive sha256(itoa(amount) + salt) gives (12, "34…") and (1, "234…") the SAME
// digest, which would let a bidder open one commitment as a bid they never
// made. This test is the reason the prefix is not cosmetic.
//
// v2: the pair is (12000, "34…") and (1200, "034…"), the same collision with
// both amounts inside MinBid..MaxBid. v1's (12, …) and (1, …) are below MinBid,
// which v2's CommitHash refuses (audit W3B-1).
func TestCommitHashIsLengthPrefixed(t *testing.T) {
	a := CommitHash(0, alice, 12000, "34abcdefghijklmn")
	b := CommitHash(0, alice, 1200, "034abcdefghijklmn")
	// Precondition: the naive concatenations really do collide.
	uassert.Equal(t, "12000"+"34abcdefghijklmn", "1200"+"034abcdefghijklmn")
	// And the length-prefixed digests do not.
	uassert.NotEqual(t, a, b)
}

func TestCommitHashShape(t *testing.T) {
	h := CommitHash(0, alice, 1_000, salt("shape"))
	uassert.Equal(t, int64(CommitmentLen), int64(len(h)))
	uassert.Equal(t, 64, len(h))
	// Lowercase hex only, exactly what assertCommitment accepts.
	for i := 0; i < len(h); i++ {
		c := h[i]
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) {
			t.Fatalf("CommitHash emitted a non-lowercase-hex byte at %d: %q", i, string(c))
		}
	}
	// Deterministic, and sensitive to both inputs.
	uassert.Equal(t, h, CommitHash(0, alice, 1_000, salt("shape")))
	uassert.NotEqual(t, h, CommitHash(0, alice, 1_001, salt("shape")))
	uassert.NotEqual(t, h, CommitHash(0, alice, 1_000, salt("shapes")))
}

// --- create, phases, commit escrow ---

func TestCreateAndPhases(cur realm, t *testing.T) {
	id := createAs(cur, sam, "a sealed lot", 0, MinCommitBlocks, MinRevealBlocks)
	seller, reserve, minDeposit, _, commitEnd, revealEnd, created, bids, revealedBids, status := SaleInfo(id)
	uassert.Equal(t, sam, seller)
	uassert.Equal(t, int64(0), reserve)
	// createAs passed 0; SaleInfo reports the RESOLVED floor, not the input.
	uassert.Equal(t, MinBid, minDeposit)
	uassert.Equal(t, MinBid, MinDeposit(id))
	uassert.Equal(t, SaleOpen, status)
	uassert.Equal(t, int64(0), bids)
	uassert.Equal(t, int64(0), revealedBids)
	uassert.Equal(t, created+MinCommitBlocks, commitEnd)
	uassert.Equal(t, commitEnd+MinRevealBlocks, revealEnd)
	uassert.Equal(t, PhaseCommit, Phase(id))
	uassert.Equal(t, MinCommitBlocks, BlocksLeft(id))
	uassert.False(t, IsCloseable(id))

	toReveal()
	uassert.Equal(t, PhaseReveal, Phase(id))
	uassert.Equal(t, MinRevealBlocks, BlocksLeft(id))
	uassert.False(t, IsCloseable(id))

	testing.SkipHeights(MinRevealBlocks)
	uassert.Equal(t, PhaseCloseable, Phase(id))
	uassert.Equal(t, int64(0), BlocksLeft(id))
	uassert.True(t, IsCloseable(id))
}

func TestCommitEscrowsAndHidesTheBid(cur realm, t *testing.T) {
	b := begin(cur)
	id := createAs(cur, sam, "hidden lot", 0, MinCommitBlocks, MinRevealBlocks)

	sealedBefore := Sealed()
	commitAs(cur, alice, id, 600_000, 500_000, "hide")
	uassert.Equal(t, sealedBefore+600_000, Sealed())
	uassert.Equal(t, int64(600_000), DepositOf(id, alice))
	uassert.Equal(t, CommitHash(id, alice, 500_000, salt("hide")), CommitmentOf(id, alice))
	uassert.False(t, HasRevealed(id, alice))
	// The bid itself is NOT readable before the opening.
	uassert.Equal(t, int64(0), RevealedAmountOf(id, alice))
	uassert.Equal(t, int64(0), WinningBid(id))
	uassert.Equal(t, int64(1), BidsOn(id))
	uassert.Equal(t, int64(0), RevealedOn(id))
	b.conserved(t, 0)
}

func TestRevealMovesSealedToRevealed(cur realm, t *testing.T) {
	b := begin(cur)
	id := createAs(cur, sam, "opening lot", 0, MinCommitBlocks, MinRevealBlocks)
	commitAs(cur, alice, id, 600_000, 500_000, "open")
	sealedAfter, revealedAfter := Sealed(), Revealed()

	toReveal()
	revealAs(cur, alice, id, 500_000, "open")

	uassert.Equal(t, sealedAfter-600_000, Sealed())
	uassert.Equal(t, revealedAfter+600_000, Revealed())
	uassert.True(t, HasRevealed(id, alice))
	uassert.Equal(t, int64(500_000), RevealedAmountOf(id, alice))
	uassert.Equal(t, int64(500_000), WinningBid(id))
	uassert.Equal(t, int64(1), RevealedOn(id))
	// No coins moved: opening is bookkeeping only.
	b.conserved(t, 0)
}

// --- the clearing rule: the winner pays the SECOND price ---

func TestWinnerPaysSecondPrice(cur realm, t *testing.T) {
	b := begin(cur)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	SetFeeBps(cross(cur), 250) // 2.5%, snapshotted into the next sale

	id := createAs(cur, sam, "vickrey lot", 0, MinCommitBlocks, MinRevealBlocks)
	commitAs(cur, alice, id, 1_000_000, 1_000_000, "a")
	commitAs(cur, bob, id, 800_000, 800_000, "b")
	commitAs(cur, dave, id, 600_000, 600_000, "d")

	toReveal()
	revealAs(cur, alice, id, 1_000_000, "a")
	revealAs(cur, bob, id, 800_000, "b")
	revealAs(cur, dave, id, 600_000, "d")

	uassert.Equal(t, int64(1_000_000), WinningBid(id))
	uassert.Equal(t, int64(800_000), SecondBid(id))
	uassert.Equal(t, int64(800_000), ProvisionalPrice(id))

	testing.SkipHeights(MinRevealBlocks)
	closeAs(cur, carol, id) // permissionless: a third party closes it

	uassert.Equal(t, SaleSettled, Status(id))
	uassert.Equal(t, alice, Winner(id))
	// The winner bid 1,000,000 and PAYS 800,000 — the second price.
	uassert.Equal(t, int64(800_000), Price(id))
	uassert.Equal(t, int64(1_000_000), WinningBid(id))
	// Change back to the winner, fee-free.
	uassert.Equal(t, int64(200_000), ClaimableOf(alice))
	// Losers refunded in full, fee-free.
	uassert.Equal(t, int64(800_000), ClaimableOf(bob))
	uassert.Equal(t, int64(600_000), ClaimableOf(dave))
	// Seller credited the PRICE net of 2.5%: 800,000 -> 780,000 + 20,000 fee.
	uassert.Equal(t, int64(780_000), ClaimableOf(sam))
	uassert.Equal(t, int64(20_000), FeesAccrued())
	// Both held buckets drained for this sale.
	uassert.Equal(t, b.sealed, Sealed())
	uassert.Equal(t, b.revealed, Revealed())
	uassert.Equal(t, int64(0), ForfeitedOf(id))

	// A second Close is refused.
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginCaller(carol)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "sale is settled", func() { Close(cross(cur), id) })

	// Drain everyone and close to a zero delta.
	claimAllAs(cur, alice)
	claimAllAs(cur, bob)
	claimAllAs(cur, dave)
	claimAllAs(cur, sam)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	WithdrawFees(cross(cur))
	b.conserved(t, 0)
	uassert.Equal(t, Sealed()+Revealed()+Liabilities(), Held())

	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	SetFeeBps(cross(cur), 0)
}

// A lone revealer still pays something: the price floors at MinBid, so a
// single bid does not clear for nothing.
func TestLoneBidderPaysTheMinBidFloor(cur realm, t *testing.T) {
	b := begin(cur)
	id := createAs(cur, sam, "lonely lot", 0, MinCommitBlocks, MinRevealBlocks)
	commitAs(cur, alice, id, 50_000, 50_000, "lone")
	toReveal()
	revealAs(cur, alice, id, 50_000, "lone")
	uassert.Equal(t, int64(0), SecondBid(id))
	uassert.Equal(t, MinBid, ProvisionalPrice(id))

	testing.SkipHeights(MinRevealBlocks)
	closeAs(cur, carol, id)

	uassert.Equal(t, SaleSettled, Status(id))
	uassert.Equal(t, alice, Winner(id))
	uassert.Equal(t, MinBid, Price(id))
	uassert.Equal(t, int64(50_000)-MinBid, ClaimableOf(alice))
	uassert.Equal(t, MinBid, ClaimableOf(sam)) // fee is 0 in this test
	b.conserved(t, 0)

	claimAllAs(cur, alice)
	claimAllAs(cur, sam)
	b.conserved(t, 0)
}

// The reserve is honoured as a PRICE, not merely as a veto: when the second
// bid is under it, the winner pays the reserve.
func TestReserveFloorsThePrice(cur realm, t *testing.T) {
	b := begin(cur)
	id := createAs(cur, sam, "reserved lot", 500_000, MinCommitBlocks, MinRevealBlocks)
	// The reserve is also the deposit floor on this sale (createAs passed 0, so
	// minDeposit resolved to max(MinBid, reserve) = 500,000), which is why bob
	// escrows 500,000 to bid 300,000: a bid under the reserve cannot win, so
	// escrowing less than the reserve would buy only a slot. Audit Y1.
	uassert.Equal(t, int64(500_000), MinDeposit(id))
	commitAs(cur, alice, id, 900_000, 900_000, "ra")
	commitAs(cur, bob, id, 500_000, 300_000, "rb")
	toReveal()
	revealAs(cur, alice, id, 900_000, "ra")
	revealAs(cur, bob, id, 300_000, "rb")
	uassert.Equal(t, int64(300_000), SecondBid(id))
	uassert.Equal(t, int64(500_000), ProvisionalPrice(id)) // reserve, not 300,000

	testing.SkipHeights(MinRevealBlocks)
	closeAs(cur, carol, id)

	uassert.Equal(t, alice, Winner(id))
	uassert.Equal(t, int64(500_000), Price(id))
	uassert.Equal(t, int64(400_000), ClaimableOf(alice)) // 900,000 - 500,000
	// A loser is refunded their whole DEPOSIT, not their bid: 500,000 escrowed
	// behind a 300,000 bid comes back in full.
	uassert.Equal(t, int64(500_000), ClaimableOf(bob))
	uassert.Equal(t, int64(500_000), ClaimableOf(sam))
	b.conserved(t, 0)

	claimAllAs(cur, alice)
	claimAllAs(cur, bob)
	claimAllAs(cur, sam)
	b.conserved(t, 0)
}

func TestBelowReserveIsUnsoldAndRefundsEveryone(cur realm, t *testing.T) {
	b := begin(cur)
	id := createAs(cur, sam, "unmet lot", 500_000, MinCommitBlocks, MinRevealBlocks)
	// A deposit far larger than the bid: the FULL deposit comes back, not the
	// bid. 500,000 is this sale's entry price (= its reserve); the bid under it
	// is what makes the sale unsold.
	commitAs(cur, alice, id, 500_000, 100_000, "ua")
	toReveal()
	revealAs(cur, alice, id, 100_000, "ua")
	uassert.Equal(t, int64(0), ProvisionalPrice(id)) // cannot clear under the reserve

	testing.SkipHeights(MinRevealBlocks)
	closeAs(cur, carol, id)

	uassert.Equal(t, SaleUnsold, Status(id))
	uassert.Equal(t, address(""), Winner(id))
	uassert.Equal(t, int64(0), Price(id))
	uassert.Equal(t, int64(500_000), ClaimableOf(alice)) // whole deposit, not the 100,000 bid
	uassert.Equal(t, int64(0), ClaimableOf(sam))
	uassert.Equal(t, int64(0), ForfeitedOf(id))
	b.conserved(t, 0)

	claimAllAs(cur, alice)
	b.conserved(t, 0)
}

func TestNoRevealAtAllIsUnsoldAndForfeits(cur realm, t *testing.T) {
	b := begin(cur)
	forfeitedBefore := ForfeitedTotal()
	id := createAs(cur, sam, "silent lot", 0, MinCommitBlocks, MinRevealBlocks)
	commitAs(cur, alice, id, 300_000, 250_000, "sa")
	commitAs(cur, bob, id, 400_000, 350_000, "sb")

	toClose()
	closeAs(cur, carol, id)

	// Nobody opened, so there is no winner and every deposit is liquidated.
	uassert.Equal(t, SaleUnsold, Status(id))
	uassert.Equal(t, address(""), Winner(id))
	uassert.Equal(t, int64(700_000), ForfeitedOf(id))
	uassert.Equal(t, forfeitedBefore+700_000, ForfeitedTotal())
	uassert.Equal(t, int64(700_000), ClaimableOf(sam))
	uassert.Equal(t, int64(0), ClaimableOf(alice))
	uassert.Equal(t, int64(0), ClaimableOf(bob))
	uassert.Equal(t, b.sealed, Sealed())
	b.conserved(t, 0)

	claimAllAs(cur, sam)
	b.conserved(t, 0)
}

// Withholding never pays the withholder, and the forfeit is credited FEE-FREE
// — only the sale price pays the fee. With a 2.5% fee the seller's balance is
// 500,000 + 975 and the fee pot is 25: if the forfeit were feed the pot would
// be 12,525 instead.
func TestWithholdingForfeitsToSellerFeeFree(cur realm, t *testing.T) {
	b := begin(cur)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	SetFeeBps(cross(cur), 250)

	id := createAs(cur, sam, "withheld lot", 0, MinCommitBlocks, MinRevealBlocks)
	commitAs(cur, alice, id, 400_000, 300_000, "wa")
	commitAs(cur, bob, id, 500_000, 450_000, "wb") // bob never reveals

	toReveal()
	revealAs(cur, alice, id, 300_000, "wa")

	testing.SkipHeights(MinRevealBlocks)
	closeAs(cur, carol, id)

	uassert.Equal(t, SaleSettled, Status(id))
	uassert.Equal(t, alice, Winner(id))
	// Bob's bid never entered the clearing scan, so the second price is the
	// MinBid floor and alice pays 1,000 for a 300,000 bid.
	uassert.Equal(t, int64(0), SecondBid(id))
	uassert.Equal(t, MinBid, Price(id))
	uassert.Equal(t, int64(400_000)-MinBid, ClaimableOf(alice))
	// Bob gets NOTHING back.
	uassert.Equal(t, int64(0), ClaimableOf(bob))
	uassert.Equal(t, int64(500_000), ForfeitedOf(id))
	// 500,000 forfeit fee-free + 1,000 price net of 2.5% (= 975); fee pot 25.
	uassert.Equal(t, int64(500_975), ClaimableOf(sam))
	uassert.Equal(t, int64(25), FeesAccrued())
	b.conserved(t, 0)

	claimAllAs(cur, alice)
	claimAllAs(cur, sam)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	WithdrawFees(cross(cur))
	b.conserved(t, 0)
	uassert.Equal(t, Sealed()+Revealed()+Liabilities(), Held())

	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	SetFeeBps(cross(cur), 0)
}

// A tie on the highest bid resolves to the EARLIEST opening, and because the
// tie sets the second price equal to the first, the tied winner pays their
// full bid rather than profiting from the collision.
func TestTieGoesToEarliestRevealAndPaysFullBid(cur realm, t *testing.T) {
	b := begin(cur)
	id := createAs(cur, sam, "tied lot", 0, MinCommitBlocks, MinRevealBlocks)
	// Different deposits, identical bids, and bob commits FIRST — so storage
	// order and reveal order disagree, which is the point of the test.
	commitAs(cur, bob, id, 700_000, 500_000, "tb")
	commitAs(cur, alice, id, 600_000, 500_000, "ta")

	toReveal()
	revealAs(cur, alice, id, 500_000, "ta") // revealSeq 1
	revealAs(cur, bob, id, 500_000, "tb")   // revealSeq 2

	uassert.Equal(t, int64(500_000), WinningBid(id))
	uassert.Equal(t, int64(500_000), SecondBid(id)) // the tie IS the second price

	testing.SkipHeights(MinRevealBlocks)
	closeAs(cur, carol, id)

	uassert.Equal(t, alice, Winner(id)) // earliest opening, not earliest commit
	uassert.Equal(t, int64(500_000), Price(id))
	uassert.Equal(t, int64(100_000), ClaimableOf(alice)) // 600,000 - 500,000
	uassert.Equal(t, int64(700_000), ClaimableOf(bob))   // full refund
	uassert.Equal(t, int64(500_000), ClaimableOf(sam))
	b.conserved(t, 0)

	claimAllAs(cur, alice)
	claimAllAs(cur, bob)
	claimAllAs(cur, sam)
	b.conserved(t, 0)
}

// A winner whose deposit exactly equals the price gets zero change, which the
// ledger would reject as an invalid amount — the guard is `change > 0`.
func TestZeroChangeWinnerDoesNotAbort(cur realm, t *testing.T) {
	b := begin(cur)
	id := createAs(cur, sam, "exact lot", 0, MinCommitBlocks, MinRevealBlocks)
	// Both bid the same amount with deposits equal to their bids; the tie
	// makes price == bid, so the winner's change is exactly 0.
	commitAs(cur, alice, id, 500_000, 500_000, "za")
	commitAs(cur, bob, id, 500_000, 500_000, "zb")
	toReveal()
	revealAs(cur, alice, id, 500_000, "za")
	revealAs(cur, bob, id, 500_000, "zb")

	testing.SkipHeights(MinRevealBlocks)
	closeAs(cur, carol, id)

	uassert.Equal(t, alice, Winner(id))
	uassert.Equal(t, int64(500_000), Price(id))
	uassert.Equal(t, int64(0), ClaimableOf(alice)) // zero change, no abort
	uassert.Equal(t, int64(500_000), ClaimableOf(bob))
	uassert.Equal(t, int64(500_000), ClaimableOf(sam))
	b.conserved(t, 0)

	claimAllAs(cur, bob)
	claimAllAs(cur, sam)
	b.conserved(t, 0)
}

// --- reveal validation ---

func TestRevealRejectsWrongSaltAndWrongAmount(cur realm, t *testing.T) {
	id := createAs(cur, sam, "mismatch lot", 0, MinCommitBlocks, MinRevealBlocks)
	commitAs(cur, alice, id, 600_000, 500_000, "mm")
	toReveal()

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "do not match the commitment", func() {
		Reveal(cross(cur), id, 500_000, salt("wrong"))
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "do not match the commitment", func() {
		Reveal(cross(cur), id, 499_999, salt("mm"))
	})
	// The honest opening still works afterwards.
	revealAs(cur, alice, id, 500_000, "mm")
	uassert.True(t, HasRevealed(id, alice))
	// And is not repeatable.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "already revealed", func() {
		Reveal(cross(cur), id, 500_000, salt("mm"))
	})
}

// The deposit-as-ceiling rule: a commitment above the escrow has no valid
// opening, which is what makes the escrow sufficient collateral for the bid.
func TestRevealRejectsAmountAboveDeposit(cur realm, t *testing.T) {
	id := createAs(cur, sam, "overcommitted lot", 0, MinCommitBlocks, MinRevealBlocks)
	commitAs(cur, alice, id, 100_000, 900_000, "over")
	toReveal()
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "exceeds the escrowed deposit", func() {
		Reveal(cross(cur), id, 900_000, salt("over"))
	})
	// Nor can she open it as a smaller bid — that would not match the hash.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "do not match the commitment", func() {
		Reveal(cross(cur), id, 100_000, salt("over"))
	})
}

func TestRevealBoundsAndSaltLength(cur realm, t *testing.T) {
	id := createAs(cur, sam, "bounds lot", 0, MinCommitBlocks, MinRevealBlocks)
	commitAs(cur, alice, id, 600_000, 500_000, "bd")
	toReveal()

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "salt must be", func() {
		Reveal(cross(cur), id, 500_000, strings.Repeat("x", MinSaltLen-1))
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "salt must be", func() {
		Reveal(cross(cur), id, 500_000, strings.Repeat("x", MaxSaltLen+1))
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "amount must be", func() {
		Reveal(cross(cur), id, MinBid-1, salt("bd"))
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "amount must be", func() {
		Reveal(cross(cur), id, MaxBid+1, salt("bd"))
	})
}

func TestRevealWithoutCommitmentRejected(cur realm, t *testing.T) {
	id := createAs(cur, sam, "stranger lot", 0, MinCommitBlocks, MinRevealBlocks)
	commitAs(cur, alice, id, 600_000, 500_000, "st")
	toReveal()
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "no commitment from caller", func() {
		Reveal(cross(cur), id, 500_000, salt("st"))
	})
}

// --- window guards ---

func TestWindowGuards(cur realm, t *testing.T) {
	id := createAs(cur, sam, "windowed lot", 0, MinCommitBlocks, MinRevealBlocks)
	// Revealing before the commit window shuts is refused — otherwise the
	// first opening would hand everyone else a target to outbid.
	commitAs(cur, alice, id, 600_000, 500_000, "wg")
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "reveal window opens at height", func() {
		Reveal(cross(cur), id, 500_000, salt("wg"))
	})
	// Closing before the reveal window shuts is refused.
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginCaller(carol)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "reveal window has not closed", func() { Close(cross(cur), id) })

	toReveal()
	// Committing after the commit window shuts is refused.
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	testing.SetOriginSend(ugnot(100_000))
	testing.IssueCoins(Address(), ugnot(100_000))
	uassert.AbortsContains(t, cur, "commit window has closed", func() {
		Commit(cross(cur), id, CommitHash(id, bob, 100_000, salt("late")))
	})

	testing.SkipHeights(MinRevealBlocks)
	// Revealing after the reveal window shuts is refused.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "reveal window closed at height", func() {
		Reveal(cross(cur), id, 500_000, salt("wg"))
	})
	// And now Close works.
	closeAs(cur, carol, id)
	uassert.Equal(t, SaleUnsold, Status(id))
}

// --- commit validation ---

func TestCommitmentFormatGuards(cur realm, t *testing.T) {
	id := createAs(cur, sam, "format lot", 0, MinCommitBlocks, MinRevealBlocks)
	good := CommitHash(id, alice, 500_000, salt("fm"))

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(ugnot(500_000))
	testing.IssueCoins(Address(), ugnot(500_000))
	uassert.AbortsContains(t, cur, "lowercase hex characters", func() {
		Commit(cross(cur), id, good[:len(good)-1])
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(ugnot(500_000))
	testing.IssueCoins(Address(), ugnot(500_000))
	uassert.AbortsContains(t, cur, "lowercase hex characters", func() {
		Commit(cross(cur), id, good+"0")
	})
	// Uppercase is REFUSED rather than normalised: CommitHash emits lowercase,
	// so an uppercase commitment could never be opened and the deposit would
	// be a silent total loss.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(ugnot(500_000))
	testing.IssueCoins(Address(), ugnot(500_000))
	uassert.AbortsContains(t, cur, "lowercase hex", func() {
		Commit(cross(cur), id, strings.ToUpper(good))
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(ugnot(500_000))
	testing.IssueCoins(Address(), ugnot(500_000))
	uassert.AbortsContains(t, cur, "lowercase hex", func() {
		Commit(cross(cur), id, strings.Repeat("z", CommitmentLen))
	})
	// The good one lands.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(ugnot(500_000))
	testing.IssueCoins(Address(), ugnot(500_000))
	Commit(cross(cur), id, good)
	uassert.Equal(t, good, CommitmentOf(id, alice))
}

func TestCommitDuplicateAndPerBidderGuards(cur realm, t *testing.T) {
	id := createAs(cur, sam, "duplicate lot", 0, MinCommitBlocks, MinRevealBlocks)
	commitAs(cur, alice, id, 600_000, 500_000, "dup")

	// One commitment per bidder per sale.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(ugnot(100_000))
	testing.IssueCoins(Address(), ugnot(100_000))
	uassert.AbortsContains(t, cur, "already committed to this sale", func() {
		Commit(cross(cur), id, CommitHash(id, alice, 400_000, salt("dup2")))
	})

	// v3 (audit W3B-3): copying another bidder's hash is NO LONGER refused.
	// v2 refused it first-come, which let a copier lock the author out; the
	// commitment now binds the bidder, so the copy can never be opened by the
	// copier and simply forfeits its deposit at Close. The full scenario (the
	// author unblocked, the copier unable to open) is
	// TestV3a_CopiedCommitmentNeitherBlocksTheAuthorNorOpensForTheCopier.
	copied := CommitmentOf(id, alice)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	testing.SetOriginSend(ugnot(600_000))
	testing.IssueCoins(Address(), ugnot(600_000))
	uassert.NotAborts(t, cur, func() { Commit(cross(cur), id, copied) })
	uassert.Equal(t, copied, CommitmentOf(id, bob))
	uassert.Equal(t, int64(2), BidsOn(id))
}

func TestSellerCannotBidAndDepositBounds(cur realm, t *testing.T) {
	id := createAs(cur, sam, "selfbid lot", 0, MinCommitBlocks, MinRevealBlocks)

	testing.SetRealm(testing.NewUserRealm(sam))
	testing.SetOriginCaller(sam)
	testing.SetOriginSend(ugnot(500_000))
	testing.IssueCoins(Address(), ugnot(500_000))
	uassert.AbortsContains(t, cur, "seller cannot bid", func() {
		Commit(cross(cur), id, CommitHash(id, sam, 500_000, salt("self")))
	})

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(ugnot(MinBid - 1))
	testing.IssueCoins(Address(), ugnot(MinBid-1))
	uassert.AbortsContains(t, cur, "deposit must be", func() {
		Commit(cross(cur), id, CommitHash(id, alice, MinBid, salt("small")))
	})
}

func TestPerSaleBidderLimit(cur realm, t *testing.T) {
	id := createAs(cur, sam, "crowded lot", 0, MinCommitBlocks, MinRevealBlocks)
	for i := 0; i < MaxBiddersPerSale; i++ {
		tag := "crowd" + itoa(int64(i))
		commitAs(cur, testutils.TestAddress("sbc"+tag), id, 10_000, 10_000, tag)
	}
	uassert.Equal(t, int64(MaxBiddersPerSale), BidsOn(id))

	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginCaller(carol)
	testing.SetOriginSend(ugnot(10_000))
	testing.IssueCoins(Address(), ugnot(10_000))
	uassert.AbortsContains(t, cur, "per-sale bidder limit reached", func() {
		Commit(cross(cur), id, CommitHash(id, carol, 10_000, salt("overflow")))
	})
}

// --- create bounds, cancel, limits ---

func TestCreateSaleBounds(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(sam))
	testing.SetOriginCaller(sam)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "lot description must be", func() {
		CreateSale(cross(cur), "", 0, 0, MinCommitBlocks, MinRevealBlocks)
	})
	testing.SetRealm(testing.NewUserRealm(sam))
	testing.SetOriginCaller(sam)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "lot description must be", func() {
		CreateSale(cross(cur), strings.Repeat("x", MaxLotLen+1), 0, 0, MinCommitBlocks, MinRevealBlocks)
	})
	testing.SetRealm(testing.NewUserRealm(sam))
	testing.SetOriginCaller(sam)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "reserve must be", func() {
		CreateSale(cross(cur), "bad reserve", MinBid-1, 0, MinCommitBlocks, MinRevealBlocks)
	})
	testing.SetRealm(testing.NewUserRealm(sam))
	testing.SetOriginCaller(sam)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "reserve must be", func() {
		CreateSale(cross(cur), "bad reserve", MaxBid+1, 0, MinCommitBlocks, MinRevealBlocks)
	})
	testing.SetRealm(testing.NewUserRealm(sam))
	testing.SetOriginCaller(sam)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "commitBlocks must be", func() {
		CreateSale(cross(cur), "short commit", 0, 0, MinCommitBlocks-1, MinRevealBlocks)
	})
	testing.SetRealm(testing.NewUserRealm(sam))
	testing.SetOriginCaller(sam)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "commitBlocks must be", func() {
		CreateSale(cross(cur), "long commit", 0, 0, MaxWindowBlocks+1, MinRevealBlocks)
	})
	// The reveal floor is deliberately HIGHER than the commit floor: failing
	// to commit costs nothing, failing to reveal costs the whole deposit.
	uassert.True(t, MinRevealBlocks > MinCommitBlocks)
	testing.SetRealm(testing.NewUserRealm(sam))
	testing.SetOriginCaller(sam)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "revealBlocks must be", func() {
		CreateSale(cross(cur), "short reveal", 0, 0, MinCommitBlocks, MinRevealBlocks-1)
	})
	testing.SetRealm(testing.NewUserRealm(sam))
	testing.SetOriginCaller(sam)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "revealBlocks must be", func() {
		CreateSale(cross(cur), "long reveal", 0, 0, MinCommitBlocks, MaxWindowBlocks+1)
	})
}

// --- the per-sale entry price (audit Y1) ---

// minDeposit is bounded at create, and its floor is max(MinBid, reserve) --
// not MinBid. A deposit under the reserve cannot win anything, so permitting
// one would sell a clearing slot for less than the price of winning.
func TestMinDepositBoundsAtCreate(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(sam))
	testing.SetOriginCaller(sam)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "minDeposit must be", func() {
		CreateSale(cross(cur), "under the dust floor", 0, MinBid-1, MinCommitBlocks, MinRevealBlocks)
	})

	testing.SetRealm(testing.NewUserRealm(sam))
	testing.SetOriginCaller(sam)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "minDeposit must be", func() {
		CreateSale(cross(cur), "over the cap", 0, MaxBid+1, MinCommitBlocks, MinRevealBlocks)
	})

	// The interesting bound: legal against MinBid, illegal against the reserve.
	uassert.True(t, MinBid < 400_000)
	testing.SetRealm(testing.NewUserRealm(sam))
	testing.SetOriginCaller(sam)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "at least max(MinBid, reserve)", func() {
		CreateSale(cross(cur), "under its own reserve", 500_000, 400_000,
			MinCommitBlocks, MinRevealBlocks)
	})
}

// A 0 means "no preference" and resolves to the floor. The resolved value is
// what every reader sees -- SaleInfo, MinDeposit and Commit's own guard agree,
// so a bidder never has to re-derive max(MinBid, reserve) themselves.
func TestMinDepositResolvesToTheFloor(cur realm, t *testing.T) {
	noReserve := createAs(cur, sam, "floor: no reserve", 0, MinCommitBlocks, MinRevealBlocks)
	uassert.Equal(t, MinBid, MinDeposit(noReserve))

	reserved := createAs(cur, sam, "floor: reserved", 750_000, MinCommitBlocks, MinRevealBlocks)
	uassert.Equal(t, int64(750_000), MinDeposit(reserved))

	explicit := createDepAs(cur, sam, "floor: priced", 0, 2_000_000,
		MinCommitBlocks, MinRevealBlocks)
	uassert.Equal(t, int64(2_000_000), MinDeposit(explicit))

	// SaleInfo reports the same resolved figure, not the seller's input.
	_, _, viaInfo, _, _, _, _, _, _, _ := SaleInfo(explicit)
	uassert.Equal(t, int64(2_000_000), viaInfo)
	_, _, viaInfoDefault, _, _, _, _, _, _, _ := SaleInfo(noReserve)
	uassert.Equal(t, MinBid, viaInfoDefault)
}

// Commit reads the SALE's floor, not the global MinBid. One ugnot under it is
// refused; exactly at it is accepted.
func TestCommitRespectsPerSaleMinDeposit(cur realm, t *testing.T) {
	id := createDepAs(cur, sam, "priced lot", 0, 1_000_000,
		MinCommitBlocks, MinRevealBlocks)

	// A deposit that clears the GLOBAL floor by a wide margin and still fails.
	uassert.True(t, 999_999 > MinBid)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(ugnot(999_999))
	testing.IssueCoins(Address(), ugnot(999_999))
	uassert.AbortsContains(t, cur, "on this sale", func() {
		Commit(cross(cur), id, CommitHash(id, alice, 999_999, salt("justunder")))
	})
	uassert.Equal(t, int64(0), BidsOn(id))

	// Exactly at the floor is in. The accepted commitment is BOB's, not
	// alice's, on purpose: if the guard above ever stops refusing, alice is
	// already on this sale and a second alice commitment dies on the duplicate
	// scan -- a hard panic that kills the run before the two failed assertions
	// above are ever summarised, so the mutation reads as an unrelated crash.
	// With a different bidder it surfaces as a named FAIL on the count below.
	// Measured: the M9 sweep died in this test with "already committed to this
	// sale" and no FAIL line until this was changed.
	commitAs(cur, bob, id, 1_000_000, 1_000_000, "atfloor")
	uassert.Equal(t, int64(1), BidsOn(id))
}

// The Y1 regression. Squatting is not made impossible by an entry price -- it
// is made EXPENSIVE, and the cost is the seller's dial. Before minDeposit
// existed, filling every slot on any sale cost MaxBiddersPerSale x MinBid
// (25,000ugnot here) whatever the lot was worth, each squatter revealed a dust
// bid, and each was refunded in full fee-free: lockout for the price of gas.
//
// Both halves are asserted, because the first without the second is a claim
// about arithmetic rather than about the realm: a squatter cannot enter this
// sale at the global floor at all, and the capital a full fill now locks up
// scales with the seller's dial.
func TestEntryPriceMakesSlotSquattingExpensive(cur realm, t *testing.T) {
	cheap := createAs(cur, sam, "weakest setting", 0, MinCommitBlocks, MinRevealBlocks)
	priced := createDepAs(cur, sam, "priced against squatters", 0, 1_000_000,
		MinCommitBlocks, MinRevealBlocks)

	// The weakest setting is exactly the pre-remediation exposure, named so a
	// reader does not mistake the default for a defence.
	uassert.Equal(t, MinBid, MinDeposit(cheap))
	uassert.Equal(t, MinBid*MaxBiddersPerSale, MinDeposit(cheap)*MaxBiddersPerSale)

	// On the priced sale the same squatter is refused outright at that price.
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginCaller(carol)
	testing.SetOriginSend(ugnot(MinBid))
	testing.IssueCoins(Address(), ugnot(MinBid))
	uassert.AbortsContains(t, cur, "on this sale", func() {
		Commit(cross(cur), priced, CommitHash(priced, carol, MinBid, salt("squat")))
	})
	uassert.Equal(t, int64(0), BidsOn(priced))

	// And a full fill costs 1,000x what it cost on the weakest setting.
	uassert.Equal(t, MinDeposit(cheap)*1_000, MinDeposit(priced))
	uassert.True(t, MinDeposit(priced)*MaxBiddersPerSale > MinDeposit(cheap)*MaxBiddersPerSale)
}

// The way an entry price could have gone wrong: a sale nobody can bid on.
// Commit accepts [minDeposit, MaxBid], so an interval that closed would leave
// a sale the seller can open, cannot cancel once anyone commits, and nobody
// can enter. It cannot close -- minDeposit is bounded above by MaxBid and
// below by max(MinBid, reserve) with reserve itself capped at MaxBid -- so the
// worst case is the single point MaxBid, and this proves that point is live
// all the way through settlement rather than merely accepted by Commit.
func TestExtremeEntryPriceStillLeavesASaleBiddable(cur realm, t *testing.T) {
	b := begin(cur)
	id := createAs(cur, sam, "priced at the cap", MaxBid, MinCommitBlocks, MinRevealBlocks)
	uassert.Equal(t, MaxBid, MinDeposit(id))

	commitAs(cur, alice, id, MaxBid, MaxBid, "cap")
	uassert.Equal(t, int64(1), BidsOn(id))
	b.conserved(t, 0)

	toReveal()
	revealAs(cur, alice, id, MaxBid, "cap")
	testing.SkipHeights(MinRevealBlocks)
	closeAs(cur, carol, id)

	// A lone bid at the reserve: the second price falls back to the reserve, so
	// the winner pays their whole deposit and takes no change -- which is also
	// the zero-change path at the top of the value range.
	uassert.Equal(t, alice, Winner(id))
	uassert.Equal(t, MaxBid, Price(id))
	uassert.Equal(t, int64(0), ClaimableOf(alice))
	b.conserved(t, 0)
}

func TestCancelGuards(cur realm, t *testing.T) {
	id := createAs(cur, sam, "cancellable lot", 0, MinCommitBlocks, MinRevealBlocks)
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginCaller(carol)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "only the seller may cancel", func() { Cancel(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(sam))
	testing.SetOriginCaller(sam)
	testing.SetOriginSend(nil)
	Cancel(cross(cur), id)
	uassert.Equal(t, SaleCancelled, Status(id))
	uassert.Equal(t, SaleCancelled, Phase(id))
	uassert.Equal(t, int64(0), BlocksLeft(id))

	// A cancelled sale takes no commitment.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(ugnot(100_000))
	testing.IssueCoins(Address(), ugnot(100_000))
	uassert.AbortsContains(t, cur, "sale is cancelled", func() {
		Commit(cross(cur), id, CommitHash(id, alice, 100_000, salt("dead")))
	})

	// A sale with a standing commitment cannot be cancelled — a seller must
	// not be able to strand an escrowed deposit.
	id2 := createAs(cur, sam, "committed lot", 0, MinCommitBlocks, MinRevealBlocks)
	commitAs(cur, alice, id2, 200_000, 150_000, "cg")
	testing.SetRealm(testing.NewUserRealm(sam))
	testing.SetOriginCaller(sam)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "cannot cancel after a commitment", func() {
		Cancel(cross(cur), id2)
	})
}

func TestPerSellerLimit(cur realm, t *testing.T) {
	who := testutils.TestAddress("sbprolific")
	for i := int64(0); i < MaxSalesPerSeller; i++ {
		createAs(cur, who, "lot "+itoa(i), 0, MinCommitBlocks, MinRevealBlocks)
	}
	uassert.Equal(t, int64(MaxSalesPerSeller), SalesOf(who))
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginCaller(who)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "per-seller sale limit reached", func() {
		CreateSale(cross(cur), "one too many", 0, 0, MinCommitBlocks, MinRevealBlocks)
	})
}

func TestUnknownSale(cur realm, t *testing.T) {
	uassert.False(t, HasSale(999_999))
	uassert.PanicsContains(t, cur, "unknown sale", func() { Status(999_999) })
}

// --- no-send guards on every non-payable entrypoint ---

func TestNonPayableFunctionsRefuseCoins(cur realm, t *testing.T) {
	id := createAs(cur, sam, "nosend lot", 0, MinCommitBlocks, MinRevealBlocks)
	commitAs(cur, alice, id, 200_000, 150_000, "ns")

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(ugnot(1))
	testing.IssueCoins(Address(), ugnot(1))
	uassert.AbortsContains(t, cur, "does not accept coins", func() {
		Reveal(cross(cur), id, 150_000, salt("ns"))
	})
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginCaller(carol)
	testing.SetOriginSend(ugnot(1))
	testing.IssueCoins(Address(), ugnot(1))
	uassert.AbortsContains(t, cur, "does not accept coins", func() { Close(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(sam))
	testing.SetOriginCaller(sam)
	testing.SetOriginSend(ugnot(1))
	testing.IssueCoins(Address(), ugnot(1))
	uassert.AbortsContains(t, cur, "does not accept coins", func() { Cancel(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(sam))
	testing.SetOriginCaller(sam)
	testing.SetOriginSend(ugnot(1))
	testing.IssueCoins(Address(), ugnot(1))
	uassert.AbortsContains(t, cur, "does not accept coins", func() {
		CreateSale(cross(cur), "paid create", 0, 0, MinCommitBlocks, MinRevealBlocks)
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(ugnot(1))
	testing.IssueCoins(Address(), ugnot(1))
	uassert.AbortsContains(t, cur, "does not accept coins", func() { ClaimAll(cross(cur)) })
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(ugnot(1))
	testing.IssueCoins(Address(), ugnot(1))
	uassert.AbortsContains(t, cur, "does not accept coins", func() { Claim(cross(cur), 1) })
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(ugnot(1))
	testing.IssueCoins(Address(), ugnot(1))
	uassert.AbortsContains(t, cur, "does not accept coins", func() { SetFeeBps(cross(cur), 1) })
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(ugnot(1))
	testing.IssueCoins(Address(), ugnot(1))
	uassert.AbortsContains(t, cur, "does not accept coins", func() { SetFeeRecipient(cross(cur), carol) })
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(ugnot(1))
	testing.IssueCoins(Address(), ugnot(1))
	uassert.AbortsContains(t, cur, "does not accept coins", func() { WithdrawFees(cross(cur)) })
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(ugnot(1))
	testing.IssueCoins(Address(), ugnot(1))
	uassert.AbortsContains(t, cur, "does not accept coins", func() { SweepDenom(cross(cur), Denom) })
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(ugnot(1))
	testing.IssueCoins(Address(), ugnot(1))
	uassert.AbortsContains(t, cur, "does not accept coins", func() { TransferAdmin(cross(cur), carol) })
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginCaller(carol)
	testing.SetOriginSend(ugnot(1))
	testing.IssueCoins(Address(), ugnot(1))
	uassert.AbortsContains(t, cur, "does not accept coins", func() { AcceptAdmin(cross(cur)) })
}

// --- claims ---

func TestClaimGuards(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginCaller(carol)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "nothing to claim", func() { ClaimAll(cross(cur)) })
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginCaller(carol)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "insufficient", func() { Claim(cross(cur), 1) })
}

func TestPartialClaim(cur realm, t *testing.T) {
	b := begin(cur)
	id := createAs(cur, sam, "partial lot", 0, MinCommitBlocks, MinRevealBlocks)
	commitAs(cur, alice, id, 300_000, 200_000, "pc")
	toClose()
	closeAs(cur, carol, id) // alice never revealed; sam gets the forfeit

	uassert.Equal(t, int64(300_000), ClaimableOf(sam))
	before := coinsOf(sam)
	testing.SetRealm(testing.NewUserRealm(sam))
	testing.SetOriginCaller(sam)
	testing.SetOriginSend(nil)
	Claim(cross(cur), 100_000)
	uassert.Equal(t, before+100_000, coinsOf(sam))
	uassert.Equal(t, int64(200_000), ClaimableOf(sam))
	b.conserved(t, 0)

	claimAllAs(cur, sam)
	uassert.Equal(t, int64(0), ClaimableOf(sam))
	b.conserved(t, 0)
}

// --- administration ---

func TestAdminGuardsAndTwoStepTransfer(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginCaller(carol)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "admin only", func() { SetFeeBps(cross(cur), 1) })
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginCaller(carol)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "admin only", func() { SetFeeRecipient(cross(cur), carol) })
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginCaller(carol)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "admin only", func() { TransferAdmin(cross(cur), carol) })
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "fee must be", func() { SetFeeBps(cross(cur), MaxFeeBps+1) })
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "fee must be", func() { SetFeeBps(cross(cur), -1) })
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginCaller(carol)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "fee recipient only", func() { WithdrawFees(cross(cur)) })
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginCaller(carol)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "fee recipient only", func() { SweepDenom(cross(cur), Denom) })
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "no fees accrued", func() { WithdrawFees(cross(cur)) })

	// Two-step: staging alone does not move authority.
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	TransferAdmin(cross(cur), carol)
	uassert.Equal(t, carol, PendingAdmin())
	uassert.Equal(t, testAdmin, Admin())
	testing.SetRealm(testing.NewUserRealm(dave))
	testing.SetOriginCaller(dave)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "no admin transfer staged for caller", func() {
		AcceptAdmin(cross(cur))
	})
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginCaller(carol)
	testing.SetOriginSend(nil)
	AcceptAdmin(cross(cur))
	uassert.Equal(t, carol, Admin())
	uassert.Equal(t, address(""), PendingAdmin())

	// Hand it back so the rest of the suite keeps its admin.
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginCaller(carol)
	testing.SetOriginSend(nil)
	TransferAdmin(cross(cur), testAdmin)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	AcceptAdmin(cross(cur))
	uassert.Equal(t, testAdmin, Admin())
}

// SweepDenom must never reach an escrowed deposit, a claimable balance or the
// fee pot — the reserve is sealed + revealed + Liabilities.
func TestSweepRespectsBothHeldBuckets(cur realm, t *testing.T) {
	b := begin(cur)
	id := createAs(cur, sam, "sweep lot", 0, MinCommitBlocks, MinRevealBlocks)
	commitAs(cur, alice, id, 400_000, 300_000, "s1") // stays sealed
	commitAs(cur, bob, id, 500_000, 400_000, "s2")   // will be revealed
	toReveal()
	revealAs(cur, bob, id, 400_000, "s2")

	uassert.Equal(t, b.sealed+400_000, Sealed())
	uassert.Equal(t, b.revealed+500_000, Revealed())

	// A stray donation lands on the realm, out of band.
	surplus := int64(77_000)
	testing.IssueCoins(Address(), ugnot(surplus))

	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	before := coinsOf(testAdmin)
	SweepDenom(cross(cur), Denom)
	// Exactly the surplus leaves; both buckets and the ledger are untouched.
	uassert.Equal(t, before+surplus, coinsOf(testAdmin))
	uassert.Equal(t, b.sealed+400_000, Sealed())
	uassert.Equal(t, b.revealed+500_000, Revealed())
	uassert.Equal(t, Sealed()+Revealed()+Liabilities(), Held())
	b.conserved(t, 0)

	// A second sweep finds nothing and ABORTS rather than silently no-opping,
	// so the reserve is proven to be the whole balance, not merely most of it.
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	beforeAgain := coinsOf(testAdmin)
	uassert.AbortsContains(t, cur, "no surplus to sweep", func() {
		SweepDenom(cross(cur), Denom)
	})
	uassert.Equal(t, beforeAgain, coinsOf(testAdmin))
	b.conserved(t, 0)
}

// --- render ---

func TestRenderPaths(cur realm, t *testing.T) {
	id := createAs(cur, sam, "rendered lot", 250_000, MinCommitBlocks, MinRevealBlocks)
	home := Render("")
	uassert.True(t, strings.Contains(home, "sealedbid"))
	uassert.True(t, strings.Contains(home, "SECOND highest price"))
	uassert.True(t, strings.Contains(home, "rendered lot"))

	one := Render("sale/" + itoa(id))
	uassert.True(t, strings.Contains(one, "rendered lot"))
	uassert.True(t, strings.Contains(one, PhaseCommit))
	uassert.True(t, strings.Contains(one, "250000"))

	uassert.True(t, strings.Contains(Render("sale/notanumber"), "bad sale id"))
	uassert.True(t, strings.Contains(Render("sale/999999"), "unknown sale"))
	uassert.True(t, strings.Contains(Render("nope"), "unknown path"))

	// A settled sale renders the bid AND the lower price it cleared at.
	commitAs(cur, alice, id, 900_000, 800_000, "r1")
	commitAs(cur, bob, id, 400_000, 300_000, "r2")
	toReveal()
	revealAs(cur, alice, id, 800_000, "r1")
	revealAs(cur, bob, id, 300_000, "r2")
	uassert.True(t, strings.Contains(Render("sale/"+itoa(id)), PhaseReveal))

	testing.SkipHeights(MinRevealBlocks)
	closeAs(cur, carol, id)
	settled := Render("sale/" + itoa(id))
	uassert.True(t, strings.Contains(settled, "bid 800000"))
	uassert.True(t, strings.Contains(settled, "paid 300000"))
	uassert.True(t, strings.Contains(Render(""), "300000"))
}

// Render must sanitize caller-supplied text; a lot description is free text
// from a seller and lands in a markdown table cell.
func TestRenderSanitizesLotText(cur realm, t *testing.T) {
	id := createAs(cur, sam, "pipe|injection\nlot", 0, MinCommitBlocks, MinRevealBlocks)
	home := Render("")
	// The raw pipe would break the table; the sanitizer must have removed or
	// escaped it rather than passing it through verbatim.
	uassert.False(t, strings.Contains(home, "pipe|injection"))
	one := Render("sale/" + itoa(id))
	uassert.False(t, strings.Contains(one, "injection\nlot"))
}

// The home table's header, its separator and its rows are three independent
// string literals, so adding a column means editing three places and a
// markdown table with a mismatched separator degrades SILENTLY -- it renders
// as paragraph text, which is a plausible-looking page rather than an error.
// (Measured need: the minDeposit column made it a 9-column table.) This
// asserts the relation, never the magnitude, so adding a tenth column cannot
// make it stale.
func TestRenderHomeTableColumnsAgree(cur realm, t *testing.T) {
	createAs(cur, sam, "column count lot", 0, MinCommitBlocks, MinRevealBlocks)
	rows := strings.Split(Render(""), "\n")

	hdr := -1
	for i, l := range rows {
		if strings.HasPrefix(l, "| id |") {
			hdr = i
			break
		}
	}
	if hdr < 0 {
		t.Fatalf("no table header in Render(\"\")")
	}
	want := cellPipes(rows[hdr])
	uassert.True(t, want > 2)
	// The separator and every data row must carry the header's pipe count.
	uassert.Equal(t, want, cellPipes(rows[hdr+1]))
	data := 0
	for _, l := range rows[hdr+2:] {
		if !strings.HasPrefix(l, "|") {
			break
		}
		data++
		if got := cellPipes(l); got != want {
			t.Fatalf("row has %d delimiters, header has %d: %q", got, want, l)
		}
	}
	// And a vacuous run must not read as a full one.
	uassert.True(t, data > 0)
}

// cellPipes counts the pipes that DELIMIT cells, skipping the "\|" that
// sanitize.TableCell emits for a pipe inside a cell.
//
// The escape is the whole reason this helper exists. A plain
// strings.Count(line, "|") reported 11 on the row whose lot text is
// "pipe|injection lot" and 10 on every other row, so the first version of the
// test above failed against a table that is in fact well-formed: the counter,
// not the realm, was wrong. That is the project's Tier-2 shape -- a checker
// tripping over its subject's own escaping -- and it is worth a comment here
// because the naive version LOOKS right and fails only once some caller
// supplies a pipe.
func cellPipes(line string) int {
	n := 0
	for i := 0; i < len(line); i++ {
		if line[i] == '\\' {
			i++ // skip whatever is escaped, pipe included
			continue
		}
		if line[i] == '|' {
			n++
		}
	}
	return n
}
