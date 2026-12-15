package blindbid

import (
	"chain"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

const pkgPath = "gno.land/r/g1gqgykqww9unlvjl4j2tgjjpz4y9jw7h5d3uj8h/blindbid"

func resetState() {
	auctions = avl.Tree{}
	nextID = 0
	revealSeq = 0
}

// NOTE: SetRealm is called directly at each call site, never via a helper:
// it mutates the calling frame's cur in place, and a helper frame's cur is
// not the test's cur, so the user-call guard would see the package realm.

func fundRealm() {
	testing.IssueCoins(chain.PackageAddress(pkgPath), chain.Coins{{"ugnot", 100000000}})
}

// newAuction creates a standard auction: reserve 100, deposit/max bid 1000.
func newAuction(cur realm, seller address) int {
	testing.SetRealm(testing.NewUserRealm(seller))
	return CreateAuction(cross(cur), "Vintage synth", "One careful owner.", 100, 1000, 3600, 3600)
}

// NOTE: commits are inlined at call sites. A helper function adds a frame,
// so cross(cur) inside it surfaces the package realm as Previous() and
// trips CommitBid's user-call guard; direct calls from the test frame
// (with SetRealm user override) are the shape a maketx call produces.

func openReveal(id int) {
	a := mustGet(id)
	a.commitEnd = time.Now().Add(-time.Minute)
}

func openSettle(id int) {
	a := mustGet(id)
	a.commitEnd = time.Now().Add(-2 * time.Minute)
	a.revealEnd = time.Now().Add(-time.Minute)
}

func TestVickreyHappyPath(cur realm, t *testing.T) {
	defer resetState()
	fundRealm()
	seller := testutils.TestAddress("seller")
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	carol := testutils.TestAddress("carol")

	id := newAuction(cur, seller)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	CommitBid(cross(cur), id, ComputeCommitment(string(alice), 800, "a-salt"))
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	CommitBid(cross(cur), id, ComputeCommitment(string(bob), 500, "b-salt"))
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	CommitBid(cross(cur), id, ComputeCommitment(string(carol), 300, "c-salt"))

	openReveal(id)
	testing.SetRealm(testing.NewUserRealm(alice))
	RevealBid(cross(cur), id, 800, "a-salt")
	testing.SetRealm(testing.NewUserRealm(bob))
	RevealBid(cross(cur), id, 500, "b-salt")
	testing.SetRealm(testing.NewUserRealm(carol))
	RevealBid(cross(cur), id, 300, "c-salt")

	openSettle(id)
	testing.SetRealm(testing.NewUserRealm(carol)) // anyone may settle
	Settle(cross(cur), id)

	a := mustGet(id)
	uassert.Equal(t, alice, a.winner)
	uassert.Equal(t, int64(500), a.price) // second price, not her 800 bid
	uassert.Equal(t, int64(500), CreditOf(id, alice))  // 1000 deposit - 500 price
	uassert.Equal(t, int64(1000), CreditOf(id, bob))   // full refund
	uassert.Equal(t, int64(1000), CreditOf(id, carol)) // full refund
	uassert.Equal(t, int64(500), CreditOf(id, seller)) // the price

	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.Equal(t, int64(500), Withdraw(cross(cur), id))
	uassert.Equal(t, int64(0), CreditOf(id, alice))
	uassert.AbortsWithMessage(t, cur, "no withdrawable credit for this address", func() { Withdraw(cross(cur), id) })
}

func TestSingleBidderPaysReserve(cur realm, t *testing.T) {
	defer resetState()
	fundRealm()
	seller := testutils.TestAddress("seller")
	alice := testutils.TestAddress("alice")

	id := newAuction(cur, seller)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	CommitBid(cross(cur), id, ComputeCommitment(string(alice), 900, "s"))
	openReveal(id)
	testing.SetRealm(testing.NewUserRealm(alice))
	RevealBid(cross(cur), id, 900, "s")
	openSettle(id)
	Settle(cross(cur), id)

	a := mustGet(id)
	uassert.Equal(t, alice, a.winner)
	uassert.Equal(t, int64(100), a.price) // reserve, no second bid
	uassert.Equal(t, int64(900), CreditOf(id, alice))
	uassert.Equal(t, int64(100), CreditOf(id, seller))
}

func TestReserveNotMetAllRefunded(cur realm, t *testing.T) {
	defer resetState()
	fundRealm()
	seller := testutils.TestAddress("seller")
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	id := newAuction(cur, seller)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	CommitBid(cross(cur), id, ComputeCommitment(string(alice), 50, "a")) // below reserve 100
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	CommitBid(cross(cur), id, ComputeCommitment(string(bob), 80, "b"))
	openReveal(id)
	testing.SetRealm(testing.NewUserRealm(alice))
	RevealBid(cross(cur), id, 50, "a")
	testing.SetRealm(testing.NewUserRealm(bob))
	RevealBid(cross(cur), id, 80, "b")
	openSettle(id)
	Settle(cross(cur), id)

	a := mustGet(id)
	uassert.Equal(t, address(""), a.winner)
	uassert.Equal(t, int64(1000), CreditOf(id, alice))
	uassert.Equal(t, int64(1000), CreditOf(id, bob))
	uassert.Equal(t, int64(0), CreditOf(id, seller))
}

func TestTieEarliestRevealWinsPaysTiedAmount(cur realm, t *testing.T) {
	defer resetState()
	fundRealm()
	seller := testutils.TestAddress("seller")
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	id := newAuction(cur, seller)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	CommitBid(cross(cur), id, ComputeCommitment(string(alice), 700, "a"))
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	CommitBid(cross(cur), id, ComputeCommitment(string(bob), 700, "b"))
	openReveal(id)
	testing.SetRealm(testing.NewUserRealm(bob)) // bob reveals first
	RevealBid(cross(cur), id, 700, "b")
	testing.SetRealm(testing.NewUserRealm(alice))
	RevealBid(cross(cur), id, 700, "a")
	openSettle(id)
	Settle(cross(cur), id)

	a := mustGet(id)
	uassert.Equal(t, bob, a.winner)
	uassert.Equal(t, int64(700), a.price)
	uassert.Equal(t, int64(300), CreditOf(id, bob))
	uassert.Equal(t, int64(1000), CreditOf(id, alice))
}

func TestUnrevealedDepositForfeitedToSeller(cur realm, t *testing.T) {
	defer resetState()
	fundRealm()
	seller := testutils.TestAddress("seller")
	alice := testutils.TestAddress("alice")
	ghost := testutils.TestAddress("ghost")

	id := newAuction(cur, seller)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	CommitBid(cross(cur), id, ComputeCommitment(string(alice), 400, "a"))
	testing.SetRealm(testing.NewUserRealm(ghost))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	CommitBid(cross(cur), id, ComputeCommitment(string(ghost), 950, "g")) // highest bid, never reveals
	openReveal(id)
	testing.SetRealm(testing.NewUserRealm(alice))
	RevealBid(cross(cur), id, 400, "a")
	openSettle(id)
	Settle(cross(cur), id)

	a := mustGet(id)
	uassert.Equal(t, alice, a.winner)
	uassert.Equal(t, int64(100), a.price)                // reserve; ghost's bid never existed
	uassert.Equal(t, int64(0), CreditOf(id, ghost))      // deposit forfeited
	uassert.Equal(t, int64(1100), CreditOf(id, seller))  // 100 price + 1000 forfeit
}

func TestRevealAboveCapInvalidAndForfeits(cur realm, t *testing.T) {
	defer resetState()
	fundRealm()
	seller := testutils.TestAddress("seller")
	alice := testutils.TestAddress("alice")

	id := newAuction(cur, seller)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	CommitBid(cross(cur), id, ComputeCommitment(string(alice), 5000, "a")) // above 1000 deposit cap
	openReveal(id)
	testing.SetRealm(testing.NewUserRealm(alice))
	RevealBid(cross(cur), id, 5000, "a")
	openSettle(id)
	Settle(cross(cur), id)

	a := mustGet(id)
	uassert.Equal(t, address(""), a.winner)
	uassert.Equal(t, int64(0), CreditOf(id, alice))
	uassert.Equal(t, int64(1000), CreditOf(id, seller))
}

func TestCommitGuards(cur realm, t *testing.T) {
	defer resetState()
	seller := testutils.TestAddress("seller")
	alice := testutils.TestAddress("alice")
	id := newAuction(cur, seller)

	// Wrong deposit amount.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{"ugnot", 999}})
	uassert.AbortsWithMessage(t, cur, "send exactly the deposit in ugnot", func() {
		CommitBid(cross(cur), id, ComputeCommitment(string(alice), 500, "a"))
	})
	// Malformed commitment.
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	uassert.AbortsWithMessage(t, cur, "commitment must be 64 lowercase hex chars (sha256)", func() {
		CommitBid(cross(cur), id, "not-a-hash")
	})
	// Seller cannot bid.
	testing.SetRealm(testing.NewUserRealm(seller))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	uassert.AbortsWithMessage(t, cur, "seller cannot bid on own auction", func() {
		CommitBid(cross(cur), id, ComputeCommitment(string(seller), 500, "s"))
	})
	// Double commit.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	CommitBid(cross(cur), id, ComputeCommitment(string(alice), 500, "a"))
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	uassert.AbortsWithMessage(t, cur, "already committed a bid", func() {
		CommitBid(cross(cur), id, ComputeCommitment(string(alice), 600, "a2"))
	})
	// Commit after window closes.
	openReveal(id)
	bob := testutils.TestAddress("bob")
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	uassert.AbortsWithMessage(t, cur, "commit window closed", func() {
		CommitBid(cross(cur), id, ComputeCommitment(string(bob), 500, "b"))
	})
}

func TestRevealGuards(cur realm, t *testing.T) {
	defer resetState()
	seller := testutils.TestAddress("seller")
	alice := testutils.TestAddress("alice")
	id := newAuction(cur, seller)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	CommitBid(cross(cur), id, ComputeCommitment(string(alice), 500, "right-salt"))

	// Too early.
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "reveal window not open yet", func() {
		RevealBid(cross(cur), id, 500, "right-salt")
	})
	openReveal(id)
	// Wrong salt.
	uassert.AbortsWithMessage(t, cur, "reveal does not match commitment", func() {
		RevealBid(cross(cur), id, 500, "wrong-salt")
	})
	// Wrong amount.
	uassert.AbortsWithMessage(t, cur, "reveal does not match commitment", func() {
		RevealBid(cross(cur), id, 501, "right-salt")
	})
	// Stranger has no bid.
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("stranger")))
	uassert.AbortsWithMessage(t, cur, "no committed bid from this address", func() {
		RevealBid(cross(cur), id, 500, "right-salt")
	})
	// Correct reveal, then double reveal.
	testing.SetRealm(testing.NewUserRealm(alice))
	RevealBid(cross(cur), id, 500, "right-salt")
	uassert.AbortsWithMessage(t, cur, "bid already revealed", func() {
		RevealBid(cross(cur), id, 500, "right-salt")
	})
}

func TestSettleGuards(cur realm, t *testing.T) {
	defer resetState()
	fundRealm()
	seller := testutils.TestAddress("seller")
	alice := testutils.TestAddress("alice")
	id := newAuction(cur, seller)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	CommitBid(cross(cur), id, ComputeCommitment(string(alice), 500, "a"))

	uassert.AbortsWithMessage(t, cur, "reveal window still open", func() { Settle(cross(cur), id) })
	uassert.AbortsWithMessage(t, cur, "auction not settled yet", func() {
		testing.SetRealm(testing.NewUserRealm(alice))
		Withdraw(cross(cur), id)
	})
	openSettle(id)
	Settle(cross(cur), id)
	uassert.AbortsWithMessage(t, cur, "already settled", func() { Settle(cross(cur), id) })
}

func TestCancelRules(cur realm, t *testing.T) {
	defer resetState()
	seller := testutils.TestAddress("seller")
	alice := testutils.TestAddress("alice")

	id := newAuction(cur, seller)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "only the seller can cancel", func() { CancelAuction(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(seller))
	CancelAuction(cross(cur), id)
	uassert.Equal(t, "cancelled", mustGet(id).Phase())

	id2 := newAuction(cur, seller)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	CommitBid(cross(cur), id2, ComputeCommitment(string(alice), 500, "a"))
	testing.SetRealm(testing.NewUserRealm(seller))
	uassert.AbortsWithMessage(t, cur, "cannot cancel after bids are committed", func() { CancelAuction(cross(cur), id2) })
}

func TestCreateValidation(cur realm, t *testing.T) {
	defer resetState()
	seller := testutils.TestAddress("seller")
	testing.SetRealm(testing.NewUserRealm(seller))
	uassert.AbortsWithMessage(t, cur, "title must not be empty", func() {
		CreateAuction(cross(cur), "  ", "", 100, 1000, 3600, 3600)
	})
	uassert.AbortsWithMessage(t, cur, "reserve must be positive", func() {
		CreateAuction(cross(cur), "x", "", 0, 1000, 3600, 3600)
	})
	uassert.AbortsWithMessage(t, cur, "deposit (max bid) must be at least the reserve", func() {
		CreateAuction(cross(cur), "x", "", 1000, 100, 3600, 3600)
	})
	uassert.AbortsWithMessage(t, cur, "commit window out of range", func() {
		CreateAuction(cross(cur), "x", "", 100, 1000, 10, 3600)
	})
}

func TestCommitmentBinding(cur realm, t *testing.T) {
	// Same amount+salt, different bidder: different commitment. A copied
	// commitment cannot be opened by another address.
	a := ComputeCommitment("g1alice", 500, "salt")
	b := ComputeCommitment("g1bob", 500, "salt")
	uassert.True(t, a != b)
	uassert.Equal(t, 64, len(a))
}

func TestRender(cur realm, t *testing.T) {
	defer resetState()
	seller := testutils.TestAddress("seller")
	alice := testutils.TestAddress("alice")
	id := newAuction(cur, seller)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	CommitBid(cross(cur), id, ComputeCommitment(string(alice), 500, "a"))

	home := Render("")
	uassert.True(t, strings.Contains(home, "BlindBid"))
	uassert.True(t, strings.Contains(home, "Vintage synth"))
	detail := Render("1")
	uassert.True(t, strings.Contains(detail, "phase: **commit**"))
	uassert.True(t, strings.Contains(detail, "committed"))
	// Sealed amount must not leak in render before reveal.
	uassert.False(t, strings.Contains(detail, "500ugnot"))
	uassert.True(t, strings.Contains(Render("999"), "404"))
}
