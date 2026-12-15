package hearthside

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// resetState returns all realm state to a fresh tavern. gno test
// shares one VM across the package's test functions, so every test
// resets first and uses unique user addresses; bank balances are
// asserted as deltas. deployer and pkgPath (set by init) survive.
func resetState() {
	rounds = avl.NewTree()
	contribs = avl.NewTree()
	entries = avl.NewTree()
	cheered = avl.NewTree()
	lastSign = avl.NewTree()
	tipsByAddr = avl.NewTree()
	nextRoundID = 0
	nextEntryID = 0
	heldUgnot = 0
	heldTips = 0
	totalTips = 0
	tipCount = 0
	keeper = ""
	deployer = "" // tests exercise the claim-on-first-use path
	testing.SetOriginSend(chain.Coins{})
	testing.SetHeight(1000)
}

func testPkgAddr() address {
	return chain.PackageAddress(pkgPath)
}

// fund mirrors an on-chain send envelope: the realm's bank balance is
// credited and OriginSend reports the same amount. Call it after
// testing.SetRealm and immediately before the payable cross call.
func fund(amount int64) {
	coins := chain.Coins{{Denom: "ugnot", Amount: amount}}
	testing.IssueCoins(testPkgAddr(), coins)
	testing.SetOriginSend(coins)
}

func bal(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, "ugnot")
}

func TestOpenRoundWithChipAndExcessRefund(cur realm, t *testing.T) {
	resetState()
	host := testutils.TestAddress("host1")
	payee := testutils.TestAddress("payee1")
	realmBal0 := bal(testPkgAddr())

	testing.SetRealm(testing.NewUserRealm(host))
	fund(12_000_000)
	id := OpenRound(cross(cur), "Friday stew night", payee, 10_000_000, 5000)

	uassert.Equal(t, 1, id)
	uassert.Equal(t, int64(10_000_000), ContributionOf(id, host))
	uassert.Equal(t, int64(10_000_000), HeldUgnot())
	uassert.True(t, strings.Contains(RoundStatus(id), "funded"))
	// Excess 2 GNOT came straight back to the host.
	uassert.Equal(t, int64(2_000_000), bal(host))
	uassert.Equal(t, int64(10_000_000), bal(testPkgAddr())-realmBal0)
}

func TestChipInCapsAtTarget(cur realm, t *testing.T) {
	resetState()
	host := testutils.TestAddress("host2")
	payee := testutils.TestAddress("payee2")
	alice := testutils.TestAddress("alice2")
	bob := testutils.TestAddress("bob2")

	testing.SetRealm(testing.NewUserRealm(host))
	testing.SetOriginSend(chain.Coins{})
	id := OpenRound(cross(cur), "Ale fund", payee, 5_000_000, 5000)

	testing.SetRealm(testing.NewUserRealm(alice))
	fund(3_000_000)
	uassert.Equal(t, int64(3_000_000), ChipIn(cross(cur), id))

	testing.SetRealm(testing.NewUserRealm(bob))
	fund(4_000_000)
	// Only 2 GNOT of room remains; the other 2 come back.
	uassert.Equal(t, int64(2_000_000), ChipIn(cross(cur), id))
	uassert.Equal(t, int64(2_000_000), bal(bob))
	uassert.Equal(t, int64(5_000_000), HeldUgnot())
	uassert.True(t, strings.Contains(RoundStatus(id), "funded"))

	// A funded round takes no more chips.
	testing.SetRealm(testing.NewUserRealm(alice))
	fund(1_000_000)
	uassert.AbortsContains(t, cur, "not open for chips", func() { ChipIn(cross(cur), id) })
}

func TestSettlePaysPayee(cur realm, t *testing.T) {
	resetState()
	host := testutils.TestAddress("host3")
	payee := testutils.TestAddress("payee3")
	alice := testutils.TestAddress("alice3")

	testing.SetRealm(testing.NewUserRealm(host))
	fund(4_000_000)
	id := OpenRound(cross(cur), "Band night", payee, 4_000_000, 5000)

	// Only the host may settle.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsContains(t, cur, "only the host may settle", func() { SettleRound(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(host))
	SettleRound(cross(cur), id)
	uassert.Equal(t, int64(4_000_000), bal(payee))
	uassert.Equal(t, int64(0), HeldUgnot())
	uassert.Equal(t, "settled", RoundStatus(id))

	// Settled is final: no second settle, no refunds.
	uassert.AbortsContains(t, cur, "not funded", func() { SettleRound(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(host))
	uassert.AbortsContains(t, cur, "refunds are not open", func() { Refund(cross(cur), id) })
}

func TestCancelAndRefund(cur realm, t *testing.T) {
	resetState()
	host := testutils.TestAddress("host4")
	payee := testutils.TestAddress("payee4")
	alice := testutils.TestAddress("alice4")
	bob := testutils.TestAddress("bob4")

	testing.SetRealm(testing.NewUserRealm(host))
	testing.SetOriginSend(chain.Coins{})
	id := OpenRound(cross(cur), "Quiz night", payee, 9_000_000, 5000)

	testing.SetRealm(testing.NewUserRealm(alice))
	fund(3_000_000)
	ChipIn(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(bob))
	fund(2_000_000)
	ChipIn(cross(cur), id)
	uassert.Equal(t, int64(5_000_000), HeldUgnot())

	// Refunds are closed while the round is live.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsContains(t, cur, "refunds are not open", func() { Refund(cross(cur), id) })
	// Only the host may cancel.
	uassert.AbortsContains(t, cur, "only the host may cancel", func() { CancelRound(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(host))
	CancelRound(cross(cur), id)
	uassert.True(t, strings.Contains(RoundStatus(id), "cancelled"))

	// Each contributor pulls exactly their own chip, once.
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.Equal(t, int64(3_000_000), Refund(cross(cur), id))
	uassert.Equal(t, int64(3_000_000), bal(alice))
	uassert.AbortsContains(t, cur, "nothing to refund", func() { Refund(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.Equal(t, int64(2_000_000), Refund(cross(cur), id))
	uassert.Equal(t, int64(0), HeldUgnot())

	// A cancelled round takes no chips.
	testing.SetRealm(testing.NewUserRealm(alice))
	fund(1_000_000)
	uassert.AbortsContains(t, cur, "not open for chips", func() { ChipIn(cross(cur), id) })
}

func TestExpiredRoundRefund(cur realm, t *testing.T) {
	resetState()
	host := testutils.TestAddress("host5")
	payee := testutils.TestAddress("payee5")
	alice := testutils.TestAddress("alice5")

	testing.SetRealm(testing.NewUserRealm(host))
	testing.SetOriginSend(chain.Coins{})
	id := OpenRound(cross(cur), "Short round", payee, 5_000_000, 10) // deadline 1010

	testing.SetRealm(testing.NewUserRealm(alice))
	fund(2_000_000)
	ChipIn(cross(cur), id)

	testing.SetHeight(1011)
	testing.SetRealm(testing.NewUserRealm(alice))
	fund(1_000_000)
	uassert.AbortsContains(t, cur, "deadline has passed", func() { ChipIn(cross(cur), id) })

	testing.SetOriginSend(chain.Coins{})
	uassert.Equal(t, int64(2_000_000), Refund(cross(cur), id))
	uassert.Equal(t, int64(0), HeldUgnot())
}

func TestFundedGraceRefund(cur realm, t *testing.T) {
	resetState()
	host := testutils.TestAddress("host6")
	payee := testutils.TestAddress("payee6")
	alice := testutils.TestAddress("alice6")

	testing.SetRealm(testing.NewUserRealm(host))
	testing.SetOriginSend(chain.Coins{})
	id := OpenRound(cross(cur), "Vanishing host", payee, 3_000_000, 100) // deadline 1100

	testing.SetRealm(testing.NewUserRealm(alice))
	fund(3_000_000)
	ChipIn(cross(cur), id)
	uassert.True(t, strings.Contains(RoundStatus(id), "funded"))

	// Inside the grace period the host still owns the settle, and
	// contributors cannot refund yet.
	testing.SetHeight(1100 + settleGraceBlocks)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsContains(t, cur, "refunds are not open", func() { Refund(cross(cur), id) })

	// Past the grace period the settle window closes and refunds open.
	testing.SetHeight(1100 + settleGraceBlocks + 1)
	testing.SetRealm(testing.NewUserRealm(host))
	uassert.AbortsContains(t, cur, "settle window has passed", func() { SettleRound(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.Equal(t, int64(3_000_000), Refund(cross(cur), id))
	uassert.Equal(t, "refunding", RoundStatus(id))
	uassert.Equal(t, int64(0), HeldUgnot())
	uassert.Equal(t, int64(0), bal(payee))
}

func TestOpenRoundValidation(cur realm, t *testing.T) {
	resetState()
	host := testutils.TestAddress("host7")
	payee := testutils.TestAddress("payee7")

	testing.SetRealm(testing.NewUserRealm(host))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsContains(t, cur, "title must be", func() {
		OpenRound(cross(cur), "", payee, 5_000_000, 100)
	})
	uassert.AbortsContains(t, cur, "zero address", func() {
		OpenRound(cross(cur), "Ok title", "", 5_000_000, 100)
	})
	uassert.AbortsContains(t, cur, "realm itself", func() {
		OpenRound(cross(cur), "Ok title", testPkgAddr(), 5_000_000, 100)
	})
	uassert.AbortsContains(t, cur, "target out of range", func() {
		OpenRound(cross(cur), "Ok title", payee, 10, 100)
	})
	uassert.AbortsContains(t, cur, "duration out of range", func() {
		OpenRound(cross(cur), "Ok title", payee, 5_000_000, 5)
	})
	uassert.Equal(t, 0, RoundCount())
}

func TestGuestbookAndCheers(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice8")
	bob := testutils.TestAddress("bob8")
	carol := testutils.TestAddress("carol8")

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	id := SignGuestbook(cross(cur), "Great stew, will return")
	uassert.Equal(t, 1, id)

	// Cooldown: same address, same height.
	uassert.AbortsContains(t, cur, "cooldown", func() { SignGuestbook(cross(cur), "again") })

	testing.SetHeight(1000 + signCooldownBlocks)
	id2 := SignGuestbook(cross(cur), "Second visit")
	uassert.Equal(t, 2, id2)

	// No self-cheers, one cheer per guest.
	uassert.AbortsContains(t, cur, "your own entry", func() { Cheer(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.Equal(t, 1, Cheer(cross(cur), id))
	uassert.AbortsContains(t, cur, "already cheered", func() { Cheer(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.Equal(t, 2, Cheer(cross(cur), id))
	uassert.Equal(t, 2, CheersOf(id))

	author, message, cheers, _, ok := GetEntry(id)
	uassert.True(t, ok)
	uassert.Equal(t, alice, author)
	uassert.Equal(t, "Great stew, will return", message)
	uassert.Equal(t, 2, cheers)

	_, _, _, _, ok = GetEntry(999)
	uassert.False(t, ok)
}

func TestTipJarHeldThenWithdraw(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice9")
	deployerAddr := testutils.TestAddress("deployer9")
	keeperAddr := testutils.TestAddress("keeper9")

	// Tips before a keeper is set are held by the realm.
	testing.SetRealm(testing.NewUserRealm(alice))
	fund(1_500_000)
	uassert.Equal(t, int64(1_500_000), TipKeeper(cross(cur)))
	uassert.Equal(t, int64(1_500_000), HeldTips())
	uassert.Equal(t, int64(0), bal(keeperAddr))

	// The deployer sets the keeper (in tests, the first SetKeeper
	// caller claims the deployer role init could not capture).
	testing.SetRealm(testing.NewUserRealm(deployerAddr))
	testing.SetOriginSend(chain.Coins{})
	SetKeeper(cross(cur), keeperAddr)
	uassert.Equal(t, keeperAddr, Keeper())
	uassert.Equal(t, deployerAddr, Deployer())

	// After that, only the deployer may rotate the keeper.
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "only the deployer", func() { SetKeeper(cross(cur), alice) })

	// Only the keeper may withdraw.
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "only the keeper", func() { WithdrawTips(cross(cur)) })

	testing.SetRealm(testing.NewUserRealm(keeperAddr))
	uassert.Equal(t, int64(1_500_000), WithdrawTips(cross(cur)))
	uassert.Equal(t, int64(1_500_000), bal(keeperAddr))
	uassert.Equal(t, int64(0), HeldTips())
	uassert.AbortsContains(t, cur, "no tips held", func() { WithdrawTips(cross(cur)) })

	// New tips are forwarded immediately.
	testing.SetRealm(testing.NewUserRealm(alice))
	fund(500_000)
	TipKeeper(cross(cur))
	uassert.Equal(t, int64(2_000_000), bal(keeperAddr))
	uassert.Equal(t, int64(0), HeldTips())
	uassert.Equal(t, int64(2_000_000), TotalTips())
	uassert.Equal(t, 2, TipCount())
}

func TestNonPayableRejectsCoins(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice10")

	testing.SetRealm(testing.NewUserRealm(alice))
	fund(100_000)
	uassert.AbortsContains(t, cur, "does not accept coins", func() {
		SignGuestbook(cross(cur), "paid spam")
	})
	uassert.Equal(t, 0, EntryCount())
}

func TestRenderPages(cur realm, t *testing.T) {
	resetState()
	host := testutils.TestAddress("host11")
	payee := testutils.TestAddress("payee11")
	alice := testutils.TestAddress("alice11")

	testing.SetRealm(testing.NewUserRealm(host))
	fund(2_000_000)
	id := OpenRound(cross(cur), "# Pwned [x](http://evil.example)", payee, 6_000_000, 5000)

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	entryID := SignGuestbook(cross(cur), "Lovely place")
	fund(1_000_000)
	TipKeeper(cross(cur))

	home := Render("")
	uassert.True(t, strings.Contains(home, "Hearthside"))
	uassert.True(t, strings.Contains(home, "Pwned"))
	// The injected markdown link must not survive as a live link.
	uassert.False(t, strings.Contains(home, "](http://evil.example)"))
	uassert.True(t, strings.Contains(home, "Lovely place"))

	round := Render("round/" + itoa(id))
	uassert.True(t, strings.Contains(round, "Contributors"))
	uassert.True(t, strings.Contains(round, "open"))

	uassert.True(t, strings.Contains(Render("rounds"), "Rounds"))
	uassert.True(t, strings.Contains(Render("guestbook"), "Lovely place"))
	uassert.True(t, strings.Contains(Render("entry/"+itoa(entryID)), "Cheer this entry"))
	uassert.True(t, strings.Contains(Render("help"), "OpenRound"))
	uassert.True(t, strings.Contains(Render("round/999"), "not on the board"))
	uassert.True(t, strings.Contains(Render("bogus"), "not on the board"))
	uassert.True(t, strings.Contains(Render("round/abc"), "not on the board"))
}

func TestAccountingInvariant(cur realm, t *testing.T) {
	resetState()
	host := testutils.TestAddress("host12")
	payee := testutils.TestAddress("payee12")
	alice := testutils.TestAddress("alice12")
	bob := testutils.TestAddress("bob12")
	realmBal0 := bal(testPkgAddr())

	testing.SetRealm(testing.NewUserRealm(host))
	testing.SetOriginSend(chain.Coins{})
	r1 := OpenRound(cross(cur), "Round one", payee, 8_000_000, 5000)
	r2 := OpenRound(cross(cur), "Round two", payee, 8_000_000, 5000)

	testing.SetRealm(testing.NewUserRealm(alice))
	fund(8_000_000)
	ChipIn(cross(cur), r1)
	testing.SetRealm(testing.NewUserRealm(bob))
	fund(3_000_000)
	ChipIn(cross(cur), r2)
	fund(700_000)
	TipKeeper(cross(cur)) // held: no keeper yet

	testing.SetRealm(testing.NewUserRealm(host))
	testing.SetOriginSend(chain.Coins{})
	SettleRound(cross(cur), r1)

	// Bank delta must equal accounted escrow: round two's 3 GNOT
	// plus 0.7 GNOT of held tips. Round one's 8 GNOT left to payee.
	uassert.Equal(t, int64(3_000_000), HeldUgnot())
	uassert.Equal(t, int64(700_000), HeldTips())
	uassert.Equal(t, HeldUgnot()+HeldTips(), bal(testPkgAddr())-realmBal0)
	uassert.Equal(t, int64(8_000_000), bal(payee))
}

func itoa(i int) string {
	if i == 0 {
		return "0"
	}
	digits := ""
	for i > 0 {
		digits = string(rune('0'+i%10)) + digits
		i /= 10
	}
	return digits
}
