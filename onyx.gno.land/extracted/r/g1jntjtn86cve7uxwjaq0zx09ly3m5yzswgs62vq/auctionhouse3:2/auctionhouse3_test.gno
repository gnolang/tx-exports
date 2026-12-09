package auctionhouse3

import (
	"chain"
	"chain/banker"
	"crypto/sha256"
	"encoding/hex"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// module is the deployed path; must match gnomod.toml.
const module = "gno.land/r/g1jntjtn86cve7uxwjaq0zx09ly3m5yzswgs62vq/auctionhouse3"

// Fixed window lengths used by every test: created at height 100,
// commits close at 105, reveals close at 110.
const (
	startH    = 100
	commitN   = 5
	revealN   = 5
	commitEnd = startH + commitN   // 105
	revealEnd = commitEnd + revealN // 110
)

const (
	escrowUgnot  = 10_000_000 // sponsor ceiling
	depositMinUg = 1_000_000  // minimum bond
)

// NOTE on test-harness framing: testing.SetRealm patches the *current
// frame's* captured cur. Every call to a crossing function must therefore
// be preceded by testing.SetRealm/testing.SetOriginSend calls made directly
// in the same frame — routing them through helper functions would patch the
// helper's frame and break cur.Previous() inside the crossing call.

func resetTestState() {
	auctions = avl.Tree{}
	counter = 0
}

func pkgAddr() address {
	return chain.PackageAddress(module)
}

func fund(amount int64) {
	// IssueCoins does not touch the frame's cur, so a helper is fine here.
	testing.IssueCoins(pkgAddr(), chain.Coins{{Denom: "ugnot", Amount: amount}})
}

func bal(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoins(addr).AmountOf("ugnot")
}

// --- Creation ---------------------------------------------------------------

func TestCreateAuction(cur realm, t *testing.T) {
	defer resetTestState()
	fund(1_000_000_000)

	sponsor := testutils.TestAddress("sponsor")
	testing.SetHeight(startH)
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: escrowUgnot}})

	id, createdAt := CreateAuction(cross(cur), "Photo of the Dalston ivy, sealed and anchored", commitN, revealN, depositMinUg)
	a := mustGet(1)
	uassert.Equal(t, 1, id)
	uassert.True(t, len(createdAt) > 0, "creation receipt rendered")
	uassert.Equal(t, sponsor, a.sponsor)
	uassert.Equal(t, int64(escrowUgnot), a.escrow)
	uassert.Equal(t, int64(depositMinUg), a.depositMin)
	uassert.Equal(t, int64(commitEnd), a.commitEnd)
	uassert.Equal(t, int64(revealEnd), a.revealEnd)
	uassert.Equal(t, phaseCommit, a.phaseAt(startH))
	uassert.Equal(t, 0, len(a.bids))
	uassert.Equal(t, 1, Count())

	// Phase flips with height.
	testing.SetHeight(commitEnd + 1)
	uassert.Equal(t, phaseReveal, a.phaseAt(commitEnd+1))
	testing.SetHeight(revealEnd + 1)
	uassert.Equal(t, phaseClose, a.phaseAt(revealEnd+1))
}

func TestCreateAuction_Guards(cur realm, t *testing.T) {
	defer resetTestState()
	fund(1_000_000_000)

	sponsor := testutils.TestAddress("sponsor")
	testing.SetHeight(startH)
	testing.SetRealm(testing.NewUserRealm(sponsor))

	// No coins attached.
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "attach the payout ceiling with -send (ugnot)", func() {
		CreateAuction(cross(cur), "task", commitN, revealN, depositMinUg)
	})

	// Empty description.
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: escrowUgnot}})
	uassert.AbortsWithMessage(t, cur, "description must not be empty", func() {
		CreateAuction(cross(cur), "  ", commitN, revealN, depositMinUg)
	})

	// Zero-length commit window.
	uassert.AbortsWithMessage(t, cur, "commit window too short", func() {
		CreateAuction(cross(cur), "task", 0, revealN, depositMinUg)
	})

	// Zero bond minimum.
	uassert.AbortsWithMessage(t, cur, "depositMin must be at least 1 ugnot", func() {
		CreateAuction(cross(cur), "task", commitN, revealN, 0)
	})

	// Two coins attached.
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 100}, {Denom: "token", Amount: 1}})
	uassert.AbortsWithMessage(t, cur, "attach exactly one coin (ugnot)", func() {
		CreateAuction(cross(cur), "task", commitN, revealN, depositMinUg)
	})

	uassert.Equal(t, 0, Count())
}

// --- Committing -------------------------------------------------------------

func TestCommitBid(cur realm, t *testing.T) {
	defer resetTestState()
	fund(1_000_000_000)

	sponsor := testutils.TestAddress("sponsor")
	bidder := testutils.TestAddress("bidder1")

	testing.SetHeight(startH)
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: escrowUgnot}})
	CreateAuction(cross(cur), "task", commitN, revealN, depositMinUg)

	// A sealed bid.
	testing.SetRealm(testing.NewUserRealm(bidder))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: depositMinUg}})
	CommitBid(cross(cur), 1, commitmentOf(3_000_000, "salt-salt-salt-0001"))

	a := mustGet(1)
	uassert.Equal(t, 1, len(a.bids))
	bid := a.bids[bidder.String()]
	uassert.True(t, bid != nil, "bid recorded")
	uassert.Equal(t, int64(depositMinUg), bid.deposit)
	uassert.Equal(t, commitmentOf(3_000_000, "salt-salt-salt-0001"), bid.commitment)
	uassert.False(t, bid.revealed)

	// One seal per address.
	uassert.AbortsWithMessage(t, cur, "one sealed bid per address", func() {
		CommitBid(cross(cur), 1, commitmentOf(9_000_000, "salt-salt-salt-9999"))
	})

	// Sponsor may not bid.
	testing.SetRealm(testing.NewUserRealm(sponsor))
	uassert.AbortsWithMessage(t, cur, "sponsor may not bid in their own auction", func() {
		CommitBid(cross(cur), 1, commitmentOf(1, "salt-salt-salt-sponsor"))
	})

	// Bond too small.
	poor := testutils.TestAddress("poor")
	testing.SetRealm(testing.NewUserRealm(poor))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: depositMinUg - 1}})
	uassert.AbortsWithMessage(t, cur, "bond too small: attach at least 1000000 ugnot", func() {
		CommitBid(cross(cur), 1, commitmentOf(1, "salt-salt-salt-poor"))
	})

	// Malformed commitment.
	sloppy := testutils.TestAddress("sloppy")
	testing.SetRealm(testing.NewUserRealm(sloppy))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: depositMinUg}})
	uassert.AbortsWithMessage(t, cur, "commitment must be 64 hex characters", func() {
		CommitBid(cross(cur), 1, "not-a-hash")
	})

	// Window closed.
	testing.SetHeight(commitEnd + 1)
	late := testutils.TestAddress("late")
	testing.SetRealm(testing.NewUserRealm(late))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: depositMinUg}})
	uassert.AbortsWithMessage(t, cur, "commit window closed", func() {
		CommitBid(cross(cur), 1, commitmentOf(1, "salt-salt-salt-late"))
	})

	uassert.Equal(t, 1, len(mustGet(1).bids))
}

// --- Revealing --------------------------------------------------------------

func TestRevealBid(cur realm, t *testing.T) {
	defer resetTestState()
	fund(1_000_000_000)

	sponsor := testutils.TestAddress("sponsor")
	bidder := testutils.TestAddress("bidder1")

	testing.SetHeight(startH)
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: escrowUgnot}})
	CreateAuction(cross(cur), "task", commitN, revealN, depositMinUg)

	testing.SetRealm(testing.NewUserRealm(bidder))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: depositMinUg}})
	CommitBid(cross(cur), 1, commitmentOf(3_000_000, "salt-salt-salt-0001"))

	// Too early: still the commit window.
	testing.SetHeight(startH + 1)
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "not in the reveal window", func() {
		RevealBid(cross(cur), 1, 3_000_000, "salt-salt-salt-0001")
	})

	// Reveal window.
	testing.SetHeight(commitEnd + 1)
	uassert.AbortsWithMessage(t, cur, "reveal does not match the seal", func() {
		RevealBid(cross(cur), 1, 3_000_001, "salt-salt-salt-0001")
	})
	uassert.AbortsWithMessage(t, cur, "reveal does not match the seal", func() {
		RevealBid(cross(cur), 1, 3_000_000, "salt-salt-salt-WRONG")
	})
	// A wrong attempt did not burn the seal.
	uassert.False(t, mustGet(1).bids[bidder.String()].revealed)

	RevealBid(cross(cur), 1, 3_000_000, "salt-salt-salt-0001")
	bid := mustGet(1).bids[bidder.String()]
	uassert.True(t, bid.revealed)
	uassert.Equal(t, int64(3_000_000), bid.amount)

	uassert.AbortsWithMessage(t, cur, "already revealed", func() {
		RevealBid(cross(cur), 1, 3_000_000, "salt-salt-salt-0001")
	})

	// Guards.
	stranger := testutils.TestAddress("stranger")
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, "no sealed bid from this address", func() {
		RevealBid(cross(cur), 1, 1, "salt-salt-salt-nope")
	})
}

func TestRevealBid_Guards(cur realm, t *testing.T) {
	defer resetTestState()
	fund(1_000_000_000)

	sponsor := testutils.TestAddress("sponsor")
	bidder := testutils.TestAddress("bidder1")

	testing.SetHeight(startH)
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: escrowUgnot}})
	CreateAuction(cross(cur), "task", commitN, revealN, depositMinUg)

	testing.SetRealm(testing.NewUserRealm(bidder))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: depositMinUg}})
	CommitBid(cross(cur), 1, commitmentOf(3_000_000, "salt-salt-salt-0001"))

	testing.SetHeight(commitEnd + 1)
	testing.SetOriginSend(nil)

	// Bid above the sponsor's escrow is not payable.
	uassert.AbortsWithMessage(t, cur, "bid above the sponsor's escrow", func() {
		RevealBid(cross(cur), 1, escrowUgnot+1, "salt-salt-salt-0001")
	})
	// Non-positive bid.
	uassert.AbortsWithMessage(t, cur, "bid must be positive", func() {
		RevealBid(cross(cur), 1, 0, "salt-salt-salt-0001")
	})
	// Short salt.
	uassert.AbortsWithMessage(t, cur, "salt shorter than 16 chars", func() {
		RevealBid(cross(cur), 1, 3_000_000, "short")
	})
}

// --- Settlement -------------------------------------------------------------

func TestClose_SecondPrice(cur realm, t *testing.T) {
	defer resetTestState()
	fund(1_000_000_000)

	sponsor := testutils.TestAddress("sponsor")
	b1 := testutils.TestAddress("bidderA") // 3M
	b2 := testutils.TestAddress("bidderB") // 4M
	b3 := testutils.TestAddress("bidderC") // 2M — winner

	testing.SetHeight(startH)
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: escrowUgnot}})
	CreateAuction(cross(cur), "task", commitN, revealN, depositMinUg)

	for _, b := range []struct {
		addr   address
		amount int64
		salt   string
	}{
		{b1, 3_000_000, "salt-salt-salt-bidderA"},
		{b2, 4_000_000, "salt-salt-salt-bidderB"},
		{b3, 2_000_000, "salt-salt-salt-bidderC"},
	} {
		testing.SetRealm(testing.NewUserRealm(b.addr))
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: depositMinUg}})
		CommitBid(cross(cur), 1, commitmentOf(b.amount, b.salt))
	}

	testing.SetHeight(commitEnd + 1)
	for _, b := range []struct {
		addr   address
		amount int64
		salt   string
	}{
		{b1, 3_000_000, "salt-salt-salt-bidderA"},
		{b2, 4_000_000, "salt-salt-salt-bidderB"},
		{b3, 2_000_000, "salt-salt-salt-bidderC"},
	} {
		testing.SetRealm(testing.NewUserRealm(b.addr))
		testing.SetOriginSend(nil)
		RevealBid(cross(cur), 1, b.amount, b.salt)
	}

	testing.SetHeight(revealEnd + 1)
	balSponsor, bal1, bal2, bal3 := bal(sponsor), bal(b1), bal(b2), bal(b3)

	// Too early: still inside the reveal window.
	testing.SetHeight(revealEnd)
	eager := testutils.TestAddress("eager")
	testing.SetRealm(testing.NewUserRealm(eager))
	uassert.AbortsWithMessage(t, cur, "reveal window not over yet", func() {
		Close(cross(cur), 1)
	})

	// Anyone may settle.
	testing.SetHeight(revealEnd + 1)
	bystander := testutils.TestAddress("bystander")
	testing.SetRealm(testing.NewUserRealm(bystander))
	line := Close(cross(cur), 1)
	a := mustGet(1)

	uassert.Equal(t, phaseDone, a.status)
	uassert.Equal(t, b3, a.winner, "lowest bid wins")
	uassert.Equal(t, int64(3_000_000), a.winPaid, "second price paid")
	uassert.Equal(t, int64(0), a.forfeited)
	uassert.Equal(t, int64(escrowUgnot-3_000_000), a.refunded)

	// Winner: paid 3M + bond back.
	uassert.Equal(t, bal3+3_000_000+depositMinUg, bal(b3))
	// Losers: bonds back.
	uassert.Equal(t, bal1+depositMinUg, bal(b1))
	uassert.Equal(t, bal2+depositMinUg, bal(b2))
	// Sponsor: leftover escrow.
	uassert.Equal(t, balSponsor+(escrowUgnot-3_000_000), bal(sponsor))

	uassert.True(t, len(line) > 0, "settlement line rendered")
	uassert.AbortsWithMessage(t, cur, "already settled", func() {
		Close(cross(cur), 1)
	})
}

func TestClose_SingleBid(cur realm, t *testing.T) {
	defer resetTestState()
	fund(1_000_000_000)

	sponsor := testutils.TestAddress("sponsor")
	solo := testutils.TestAddress("solo")

	testing.SetHeight(startH)
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: escrowUgnot}})
	CreateAuction(cross(cur), "task", commitN, revealN, depositMinUg)

	testing.SetRealm(testing.NewUserRealm(solo))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: depositMinUg}})
	CommitBid(cross(cur), 1, commitmentOf(2_000_000, "salt-salt-salt-solo"))

	testing.SetHeight(commitEnd + 1)
	testing.SetOriginSend(nil)
	RevealBid(cross(cur), 1, 2_000_000, "salt-salt-salt-solo")

	testing.SetHeight(revealEnd + 1)
	balSolo := bal(solo)
	Close(cross(cur), 1)
	a := mustGet(1)

	uassert.Equal(t, solo, a.winner)
	// Alone in the room: pays their own price.
	uassert.Equal(t, int64(2_000_000), a.winPaid)
	uassert.Equal(t, int64(escrowUgnot-2_000_000), a.refunded)
	uassert.Equal(t, balSolo+2_000_000+depositMinUg, bal(solo))
}

func TestClose_NoValidReveals(cur realm, t *testing.T) {
	defer resetTestState()
	fund(1_000_000_000)

	sponsor := testutils.TestAddress("sponsor")
	silent := testutils.TestAddress("silent")
	shy := testutils.TestAddress("shy")

	testing.SetHeight(startH)
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: escrowUgnot}})
	CreateAuction(cross(cur), "task", commitN, revealN, depositMinUg)

	for _, b := range []struct {
		addr   address
		amount int64
		salt   string
	}{
		{silent, 1_000_000, "salt-salt-salt-silent"},
		{shy, 1_500_000, "salt-salt-salt-shy"},
	} {
		testing.SetRealm(testing.NewUserRealm(b.addr))
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: depositMinUg}})
		CommitBid(cross(cur), 1, commitmentOf(b.amount, b.salt))
	}

	// Nobody reveals.
	testing.SetHeight(revealEnd + 1)
	balSponsor := bal(sponsor)
	testing.SetRealm(testing.NewUserRealm(sponsor))
	Close(cross(cur), 1)
	a := mustGet(1)

	uassert.Equal(t, address(""), a.winner)
	uassert.Equal(t, int64(0), a.winPaid)
	uassert.Equal(t, int64(2*depositMinUg), a.forfeited, "silent seals forfeit")
	uassert.Equal(t, int64(escrowUgnot), a.refunded)
	// Sponsor: escrow back plus both forfeited bonds.
	uassert.Equal(t, balSponsor+escrowUgnot+2*depositMinUg, bal(sponsor))
}

func TestClose_TieBreak(cur realm, t *testing.T) {
	defer resetTestState()
	fund(1_000_000_000)

	sponsor := testutils.TestAddress("sponsor")
	b1 := testutils.TestAddress("tiedA")
	b2 := testutils.TestAddress("tiedB")

	testing.SetHeight(startH)
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: escrowUgnot}})
	CreateAuction(cross(cur), "task", commitN, revealN, depositMinUg)

	for _, b := range []struct {
		addr   address
		amount int64
		salt   string
	}{
		{b1, 2_000_000, "salt-salt-salt-tiedA"},
		{b2, 2_000_000, "salt-salt-salt-tiedB"},
	} {
		testing.SetRealm(testing.NewUserRealm(b.addr))
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: depositMinUg}})
		CommitBid(cross(cur), 1, commitmentOf(b.amount, b.salt))
	}

	testing.SetHeight(commitEnd + 1)
	for _, b := range []struct {
		addr   address
		amount int64
		salt   string
	}{
		{b1, 2_000_000, "salt-salt-salt-tiedA"},
		{b2, 2_000_000, "salt-salt-salt-tiedB"},
	} {
		testing.SetRealm(testing.NewUserRealm(b.addr))
		testing.SetOriginSend(nil)
		RevealBid(cross(cur), 1, b.amount, b.salt)
	}

	testing.SetHeight(revealEnd + 1)
	testing.SetRealm(testing.NewUserRealm(sponsor))
	Close(cross(cur), 1)
	a := mustGet(1)

	// Equal prices: the lexicographically smaller address wins.
	expected := b1
	if b2.String() < b1.String() {
		expected = b2
	}
	uassert.Equal(t, expected, a.winner)
	uassert.Equal(t, int64(2_000_000), a.winPaid)
}

func TestClose_BidCappedByEscrow(cur realm, t *testing.T) {
	defer resetTestState()
	fund(1_000_000_000)

	// A small ceiling auction: the payment can never exceed the escrow.
	testing.SetHeight(startH)
	sponsor := testutils.TestAddress("sponsor")
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 2_000_000}})
	CreateAuction(cross(cur), "small task", commitN, revealN, depositMinUg)

	b1 := testutils.TestAddress("smallA")
	b2 := testutils.TestAddress("smallB")
	for _, b := range []struct {
		addr   address
		amount int64
		salt   string
	}{
		{b1, 1_000_000, "salt-salt-salt-smallA"},
		{b2, 2_000_000, "salt-salt-salt-smallB"},
	} {
		testing.SetRealm(testing.NewUserRealm(b.addr))
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: depositMinUg}})
		CommitBid(cross(cur), 1, commitmentOf(b.amount, b.salt))
	}

	testing.SetHeight(commitEnd + 1)
	for _, b := range []struct {
		addr   address
		amount int64
		salt   string
	}{
		{b1, 1_000_000, "salt-salt-salt-smallA"},
		{b2, 2_000_000, "salt-salt-salt-smallB"},
	} {
		testing.SetRealm(testing.NewUserRealm(b.addr))
		testing.SetOriginSend(nil)
		RevealBid(cross(cur), 1, b.amount, b.salt)
	}

	testing.SetHeight(revealEnd + 1)
	testing.SetRealm(testing.NewUserRealm(sponsor))
	Close(cross(cur), 1)
	a := mustGet(1)

	uassert.Equal(t, b1, a.winner)
	uassert.Equal(t, int64(2_000_000), a.winPaid, "second price capped by escrow")
	uassert.Equal(t, int64(0), a.refunded)
}

// --- Reads and rendering ----------------------------------------------------

func TestDescribeAndPhases(cur realm, t *testing.T) {
	defer resetTestState()
	fund(1_000_000_000)

	sponsor := testutils.TestAddress("sponsor")
	testing.SetHeight(startH)
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: escrowUgnot}})
	CreateAuction(cross(cur), "receipt task", commitN, revealN, depositMinUg)

	uassert.Equal(t, "commit", PhaseOf(1))
	uassert.Equal(t, "no such auction", PhaseOf(99))
	uassert.Equal(t, "no such auction", Describe(99))

	testing.SetHeight(commitEnd + 2)
	uassert.Equal(t, "reveal", PhaseOf(1))
	uassert.True(t, len(Describe(1)) > 0, "describe renders")
}

func TestRender(cur realm, t *testing.T) {
	defer resetTestState()
	fund(1_000_000_000)

	sponsor := testutils.TestAddress("sponsor")
	bidder := testutils.TestAddress("bidderA")

	testing.SetHeight(startH)
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: escrowUgnot}})
	CreateAuction(cross(cur), "Photo of the Dalston ivy", commitN, revealN, depositMinUg)

	testing.SetRealm(testing.NewUserRealm(bidder))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: depositMinUg}})
	CommitBid(cross(cur), 1, commitmentOf(3_000_000, "salt-salt-salt-bidderA"))

	board := Render("")
	uassert.True(t, len(board) > 0, "board renders")
	uassert.True(t, indexOf(board, "Dalston ivy") >= 0, "task on board")
	uassert.True(t, indexOf(board, "sealed") >= 0, "phase stamp on board")

	// Detail page hides prices during the commit window.
	detail := Render("1")
	uassert.True(t, indexOf(detail, "Photo of the Dalston ivy") >= 0)
	uassert.True(t, indexOf(detail, "bids stay secrets") >= 0)

	// After settlement the detail shows the rule's result.
	testing.SetHeight(commitEnd + 1)
	testing.SetOriginSend(nil)
	RevealBid(cross(cur), 1, 3_000_000, "salt-salt-salt-bidderA")
	testing.SetHeight(revealEnd + 1)
	Close(cross(cur), 1)
	detail = Render("1")
	uassert.True(t, indexOf(detail, "settled") >= 0)
	uassert.True(t, indexOf(detail, "the second price") >= 0)

	uassert.Equal(t, "404: no such auction", Render("999"))
	uassert.Equal(t, "404: not an auction id", Render("abc"))
}

// --- Helpers ----------------------------------------------------------------

func indexOf(s, sub string) int {
	for i := 0; i+len(sub) <= len(s); i++ {
		if s[i:i+len(sub)] == sub {
			return i
		}
	}
	return -1
}

func TestCommitmentOf(t *testing.T) {
	// Deterministic, canonical, hex.
	c1 := commitmentOf(3_000_000, "salt-salt-salt-0001")
	c2 := commitmentOf(3_000_000, "salt-salt-salt-0001")
	c3 := commitmentOf(3_000_000, "salt-salt-salt-0002")
	uassert.Equal(t, c1, c2)
	uassert.True(t, c1 != c3)
	uassert.Equal(t, 64, len(c1))
	uassert.True(t, isHex64(c1))
	// The canonical form is sha256 over "<amount>|<salt>".
	sum := sha256.Sum256([]byte("3000000|salt-salt-salt-0001"))
	uassert.Equal(t, c1, hex.EncodeToString(sum[:]))
}
