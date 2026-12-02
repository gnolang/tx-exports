package sealedauction

import (
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

var (
	seller = testutils.TestAddress("seller")
	alice  = testutils.TestAddress("alice")
	bob    = testutils.TestAddress("bob")
	carol  = testutils.TestAddress("carol")

	t0        = time.Date(2026, 12, 1, 0, 0, 0, 0, time.UTC)
	inCommit  = t0.Add(30 * time.Minute)
	inReveal  = t0.Add(90 * time.Minute)
	afterAll  = t0.Add(3 * time.Hour)
	commitEnd = t0.Add(time.Hour)
	revealEnd = t0.Add(2 * time.Hour)
)

func newAuction(t *testing.T, vickrey bool) *Auction {
	a, err := New("7", seller, 10, commitEnd, revealEnd, vickrey, 10)
	urequire.NoError(t, err)
	return a
}

func commit(t *testing.T, a *Auction, who address, bid, deposit int64, salt string) {
	urequire.NoError(t, a.Commit(inCommit, who, CommitHash(a.ID, bid, salt, who), deposit))
}

// The web page computes the same hash with SubtleCrypto; this vector is
// checked on both sides (see web/hash.test.mjs).
func TestCommitHashVector(t *testing.T) {
	got := CommitHash("1", 60000000, "00ff", address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5"))
	uassert.Equal(t, "0004523f329414ace851d419530256cd0ffa758b4fe88d8624792dd542ce748d", got)
}

func TestFirstPrice(t *testing.T) {
	a := newAuction(t, false)
	commit(t, a, alice, 60, 100, "s1") // over-deposit hides the bid
	commit(t, a, bob, 45, 45, "s2")

	urequire.NoError(t, a.Reveal(inReveal, alice, 60, "s1"))
	urequire.NoError(t, a.Reveal(inReveal, bob, 45, "s2"))

	r, err := a.Settle(afterAll)
	urequire.NoError(t, err)
	uassert.True(t, r.HasWinner)
	uassert.Equal(t, alice, r.Winner)
	uassert.Equal(t, int64(60), r.Price)
	uassert.Equal(t, int64(60), r.SellerProceeds)

	got, _ := a.Claim(alice)
	uassert.Equal(t, int64(40), got) // 100 deposit - 60 price
	got, _ = a.Claim(bob)
	uassert.Equal(t, int64(45), got)
	_, err = a.Claim(bob)
	uassert.ErrorIs(t, err, ErrAlreadyClaimed)
}

func TestVickreyPaysSecondPrice(t *testing.T) {
	a := newAuction(t, true)
	commit(t, a, alice, 60, 100, "s1")
	commit(t, a, bob, 45, 50, "s2")
	commit(t, a, carol, 30, 30, "s3")
	urequire.NoError(t, a.Reveal(inReveal, carol, 30, "s3"))
	urequire.NoError(t, a.Reveal(inReveal, alice, 60, "s1"))
	urequire.NoError(t, a.Reveal(inReveal, bob, 45, "s2"))

	r, _ := a.Settle(afterAll)
	uassert.Equal(t, alice, r.Winner)
	uassert.Equal(t, int64(45), r.Price)
	got, _ := a.Claim(alice)
	uassert.Equal(t, int64(55), got)
}

func TestVickreySingleBidderPaysReserve(t *testing.T) {
	a := newAuction(t, true)
	commit(t, a, alice, 60, 60, "s1")
	urequire.NoError(t, a.Reveal(inReveal, alice, 60, "s1"))
	r, _ := a.Settle(afterAll)
	uassert.Equal(t, int64(10), r.Price)
}

func TestTieGoesToEarlierCommit(t *testing.T) {
	a := newAuction(t, true)
	commit(t, a, alice, 50, 50, "s1")
	commit(t, a, bob, 50, 50, "s2")
	// bob reveals first, alice still wins because she committed first
	urequire.NoError(t, a.Reveal(inReveal, bob, 50, "s2"))
	urequire.NoError(t, a.Reveal(inReveal, alice, 50, "s1"))
	r, _ := a.Settle(afterAll)
	uassert.Equal(t, alice, r.Winner)
	uassert.Equal(t, int64(50), r.Price) // second price == tied price
}

func TestNoRevealIsPenalized(t *testing.T) {
	a := newAuction(t, false)
	commit(t, a, alice, 60, 100, "s1")
	commit(t, a, bob, 80, 200, "s2") // bob never reveals
	urequire.NoError(t, a.Reveal(inReveal, alice, 60, "s1"))

	r, _ := a.Settle(afterAll)
	uassert.Equal(t, alice, r.Winner)
	uassert.Equal(t, int64(60+20), r.SellerProceeds) // price + 10% of 200
	got, _ := a.Claim(bob)
	uassert.Equal(t, int64(180), got)
}

func TestBelowReserveCannotWin(t *testing.T) {
	a := newAuction(t, false)
	commit(t, a, alice, 5, 20, "s1")
	urequire.NoError(t, a.Reveal(inReveal, alice, 5, "s1"))
	r, _ := a.Settle(afterAll)
	uassert.False(t, r.HasWinner)
	got, _ := a.Claim(alice)
	uassert.Equal(t, int64(20), got)
}

func TestRevealGuards(t *testing.T) {
	a := newAuction(t, false)
	commit(t, a, alice, 60, 100, "s1")
	commit(t, a, bob, 500, 100, "s2") // committed to more than deposited

	uassert.ErrorIs(t, a.Reveal(inCommit, alice, 60, "s1"), ErrWrongPhase)
	uassert.ErrorIs(t, a.Reveal(inReveal, alice, 61, "s1"), ErrHashMismatch)
	uassert.ErrorIs(t, a.Reveal(inReveal, alice, 60, "wrong"), ErrHashMismatch)
	uassert.ErrorIs(t, a.Reveal(inReveal, bob, 500, "s2"), ErrBidAboveDeposit)
	uassert.ErrorIs(t, a.Reveal(inReveal, carol, 60, "s1"), ErrNoCommit)
	urequire.NoError(t, a.Reveal(inReveal, alice, 60, "s1"))
	uassert.ErrorIs(t, a.Reveal(inReveal, alice, 60, "s1"), ErrAlreadyRevealed)
}

// Copying someone's visible commitment is useless: the hash binds the
// original bidder's address.
func TestCopiedCommitCannotBeRevealed(t *testing.T) {
	a := newAuction(t, false)
	h := CommitHash(a.ID, 60, "s1", alice)
	urequire.NoError(t, a.Commit(inCommit, alice, h, 100))
	urequire.NoError(t, a.Commit(inCommit, bob, h, 100))
	uassert.ErrorIs(t, a.Reveal(inReveal, bob, 60, "s1"), ErrHashMismatch)
}

func TestCommitGuards(t *testing.T) {
	a := newAuction(t, false)
	h := CommitHash(a.ID, 60, "s", alice)
	uassert.ErrorIs(t, a.Commit(inCommit, seller, h, 100), ErrSellerBid)
	uassert.ErrorIs(t, a.Commit(inCommit, alice, "nothex", 100), ErrBadHash)
	uassert.ErrorIs(t, a.Commit(inCommit, alice, h, 9), ErrDepositTooLow)
	uassert.ErrorIs(t, a.Commit(inReveal, alice, h, 100), ErrWrongPhase)
	urequire.NoError(t, a.Commit(inCommit, alice, h, 100))
	uassert.ErrorIs(t, a.Commit(inCommit, alice, h, 100), ErrAlreadyCommited)
}

func TestSettleAndCancel(t *testing.T) {
	a := newAuction(t, false)
	_, err := a.Settle(inReveal)
	uassert.ErrorIs(t, err, ErrWrongPhase)
	uassert.ErrorIs(t, a.Cancel(inCommit, alice), ErrNotSeller)
	urequire.NoError(t, a.Cancel(inCommit, seller))
	uassert.True(t, a.Phase(afterAll) == PhaseCancelled)

	b := newAuction(t, false)
	commit(t, b, alice, 60, 100, "s1")
	uassert.ErrorIs(t, b.Cancel(inCommit, seller), ErrHasBids)
	_, err = b.Settle(afterAll)
	urequire.NoError(t, err)
	_, err = b.Settle(afterAll)
	uassert.ErrorIs(t, err, ErrWrongPhase)
}

func TestPenalty(t *testing.T) {
	uassert.Equal(t, int64(10), Penalty(100))
	uassert.Equal(t, int64(0), Penalty(9))
	uassert.Equal(t, int64(922337203685477580), Penalty(9223372036854775807))
}

func TestStandardDeposits(t *testing.T) {
	a := newAuction(t, true)
	a.StandardDeposits = true
	h := CommitHash(a.ID, 30, "s", alice)
	uassert.ErrorIs(t, a.Commit(inCommit, alice, h, 31_000_000), ErrNonStandard)
	urequire.NoError(t, a.Commit(inCommit, alice, h, 50_000_000))

	uassert.Equal(t, int64(50_000_000), TierFor(21_000_000))
	uassert.Equal(t, int64(1_000_000), TierFor(1))
	uassert.Equal(t, int64(20_000_000), TierFor(20_000_000))
	uassert.Equal(t, int64(0), TierFor(20_000_000_000))
	uassert.True(t, IsStandardTier(5_000_000))
	uassert.False(t, IsStandardTier(5_000_001))
}
