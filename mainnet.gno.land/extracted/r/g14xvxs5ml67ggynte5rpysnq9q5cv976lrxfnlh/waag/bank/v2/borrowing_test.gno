// Tests for the v2 user flows: mint, repay, collateral, repay-in-GNOT, and
// the gates (pause, frozen feed, direct user calls).
//
// The oracle plumbing is the pattern the v1 bank proved: register three
// sources once, publish two equal prices so the median is exact, walk the
// price in <=9 percent steps when it moves. The bank's own test addresses are
// the v1 ones: every one decodes with a valid checksum, which the grc20
// ledger requires.
//
// Heights increase across the file so freshness is deterministic.
package bank

import (
	"strings"
	"testing"

	"chain"
	"chain/banker"

	"gno.land/p/g14xvxs5ml67ggynte5rpysnq9q5cv976lrxfnlh/waag/feedmath/v0"
	"gno.land/p/nt/avl/v0"
	oracle "gno.land/r/g14xvxs5ml67ggynte5rpysnq9q5cv976lrxfnlh/waag/oracle/v1"
)

var (
	testUsers = []address{bob, carol, dave, erin, alice, testDump}

	sourcesRegistered bool
	curMedian         feedmath.Price
)

// basePrice is $0.045 per GNOT: 100 GNOT = $4.50, so the 200 percent limit is
// $2.25 of debt, and 1 WUSD mints with room.
const basePrice = feedmath.Price(45000)

// ---- oracle plumbing -----------------------------------------------------

func ensureSources(cur realm) {
	if sourcesRegistered {
		return
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	oracle.RegisterSource(cross(cur), "coingecko", Asset, coingeckoKey)
	oracle.RegisterSource(cross(cur), "kraken", Asset, krakenKey)
	oracle.RegisterSource(cross(cur), "kucoin", Asset, kucoinKey)
	sourcesRegistered = true
}

func submitAs(cur realm, key address, sourceID string, price feedmath.Price) {
	testing.SetRealm(testing.NewUserRealm(key))
	oracle.SubmitPrice(cross(cur), sourceID, Asset, price)
}

func submitBothAt(cur realm, price feedmath.Price) {
	submitAs(cur, kucoinKey, "kucoin", price)
	submitAs(cur, krakenKey, "kraken", price)
}

// movePrice walks the median to target in <=9 percent steps (the deviation
// guard allows 10 percent), staying at the current height so freshness holds.
func movePrice(cur realm, target feedmath.Price) {
	if curMedian == 0 {
		submitBothAt(cur, target)
		curMedian = target
		return
	}
	p, t := int64(curMedian), int64(target)
	steps := 0
	for p != t {
		delta := t - p
		limit := p * 9 / 100
		if limit == 0 {
			limit = 1
		}
		step := t
		if delta > limit {
			step = p + limit
		} else if delta < -limit {
			step = p - limit
		}
		submitBothAt(cur, feedmath.Price(step))
		p = step
		steps++
	}
	if steps == 0 {
		submitBothAt(cur, target)
	}
	curMedian = target
}

// ---- state plumbing ------------------------------------------------------

// resetV2 restores the pristine post-init state and drains test GNOT, so every
// assertion starts from zero.
func resetV2(cur realm) {
	drainTestGnot(cross(cur))
	if b := Token.BalanceOf(poolAddr); b > 0 {
		checkErr(ledger.Burn(poolAddr, b))
	}
	for _, u := range testUsers {
		if b := Token.BalanceOf(u); b > 0 {
			checkErr(ledger.Burn(u, b))
		}
	}
	positions = avl.Tree{}
	saverShares = avl.Tree{}
	totalCollateralUgnot = 0
	totalDebtMicroWUSD = 0
	poolWusdMicro = 0
	totalShares = 0
	reserveWusdMicro = 0
	reserveGnotUgnot = 0
	badDebtMicroWUSD = 0
	pausedFlag = false
}

func drainTestGnot(cur realm) {
	bal := banker.NewReadonlyBanker().GetCoin(poolAddr, "ugnot")
	if bal > 0 {
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(poolAddr, testDump, chain.Coins{chain.NewCoin("ugnot", bal)})
	}
}

func setupV2(cur realm, h int64, price feedmath.Price) {
	ensureSources(cur)
	testing.SetHeight(h)
	resetV2(cur)
	movePrice(cur, price)
	if TotalSupply() != 0 {
		panic("setupV2: supply is not zero")
	}
}

// ---- call helpers (each crosses from the test frame) ---------------------

func mintAs(cur realm, who address, collateralUgnot, amountMicroWUSD int64) {
	testing.IssueCoins(poolAddr, chain.NewCoins(chain.NewCoin("ugnot", collateralUgnot)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", collateralUgnot)))
	testing.SetRealm(testing.NewUserRealm(who))
	Mint(cross(cur), amountMicroWUSD)
	testing.SetOriginSend(nil)
}

func addCollateralAs(cur realm, who address, amountUgnot int64) {
	testing.IssueCoins(poolAddr, chain.NewCoins(chain.NewCoin("ugnot", amountUgnot)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", amountUgnot)))
	testing.SetRealm(testing.NewUserRealm(who))
	AddCollateral(cross(cur))
	testing.SetOriginSend(nil)
}

func repayAs(cur realm, who address, amountMicroWUSD int64) {
	testing.SetRealm(testing.NewUserRealm(who))
	Repay(cross(cur), amountMicroWUSD)
}

func removeAs(cur realm, who address, amountUgnot int64) {
	testing.SetRealm(testing.NewUserRealm(who))
	RemoveCollateral(cross(cur), amountUgnot)
}

func repayGnotAs(cur realm, who address, amountUgnot int64) {
	testing.IssueCoins(poolAddr, chain.NewCoins(chain.NewCoin("ugnot", amountUgnot)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", amountUgnot)))
	testing.SetRealm(testing.NewUserRealm(who))
	RepayWithGNOT(cross(cur))
	testing.SetOriginSend(nil)
}

func pauseAs(cur realm, who address, stop bool) {
	testing.SetRealm(testing.NewUserRealm(who))
	Pause(cross(cur), stop)
}

// ---- mint ----------------------------------------------------------------

func TestMintFeeAndSplit(cur realm, t *testing.T) {
	setupV2(cur, 500, basePrice)
	mintAs(cur, bob, 100_000_000, 1_000_000) // 100 GNOT, 1 WUSD

	eq(t, "bob WUSD", BalanceOf(bob), 1_000_000)
	eq(t, "bob collateral", CollateralOf(bob), 100_000_000)
	eq(t, "bob debt", DebtOf(bob), 1_010_000)
	_, principal, fee := PositionOf(bob)
	eq(t, "bob principal", principal, 1_000_000)
	eq(t, "bob fee", fee, 10_000)
	eq(t, "supply", TotalSupply(), 1_010_000)
	eq(t, "system debt", totalDebtMicroWUSD, 1_010_000)
	eq(t, "total collateral", totalCollateralUgnot, 100_000_000)

	// No shares exist yet, so the whole fee goes to the reserve.
	eq(t, "reserve WUSD", reserveWusdMicro, 10_000)
	eq(t, "pool WUSD", poolWusdMicro, 0)
	eq(t, "reserve GNOT", reserveGnotUgnot, 0)

	page := ""
	mustNotPanic(t, "render after mint", func() { page = Render("") })
	for _, want := range []string{
		"1.010000 WUSD",
		"100.000000 GNOT",
		bob.String(),
	} {
		if !strings.Contains(page, want) {
			t.Errorf("dashboard missing %q", want)
		}
	}
}

func TestMintRefusesBelowMinimumRatio(cur realm, t *testing.T) {
	setupV2(cur, 1000, basePrice)
	testing.IssueCoins(poolAddr, chain.NewCoins(chain.NewCoin("ugnot", 44_000_000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 44_000_000)))
	testing.SetRealm(testing.NewUserRealm(carol))
	mustAbortContaining(t, "44 GNOT against 1 WUSD", "below 200 percent", func() {
		Mint(cross(cur), 1_000_000)
	})
	testing.SetOriginSend(nil)

	eq(t, "carol collateral after refusal", CollateralOf(carol), 0)
	eq(t, "carol debt after refusal", DebtOf(carol), 0)
	eq(t, "supply after refusal", TotalSupply(), 0)
	if totalCollateralUgnot != 0 {
		t.Errorf("refused mint booked collateral: %d", totalCollateralUgnot)
	}
}

func TestMintPerUserCap(cur realm, t *testing.T) {
	setupV2(cur, 1500, basePrice)

	testing.IssueCoins(poolAddr, chain.NewCoins(chain.NewCoin("ugnot", 50_000_000_000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 50_000_000_000)))
	testing.SetRealm(testing.NewUserRealm(dave))
	mustAbortContaining(t, "1,000 WUSD plus fee", "per-position cap", func() {
		Mint(cross(cur), 1_000_000_000)
	})
	testing.SetOriginSend(nil)

	mintAs(cur, dave, 50_000_000_000, 990_000_000) // 50,000 GNOT, 990 WUSD
	eq(t, "dave debt", DebtOf(dave), 999_900_000)
	if totalDebtMicroWUSD > 1_000_000_000 {
		t.Errorf("per-user cap crossed the system ceiling: %d", totalDebtMicroWUSD)
	}
}

func TestMintSystemCeiling(cur realm, t *testing.T) {
	setupV2(cur, 2000, basePrice)

	for _, u := range []address{bob, carol, dave, erin, alice} {
		mintAs(cur, u, 50_000_000_000, 990_000_000)
	}
	eq(t, "five positions", totalDebtMicroWUSD, 4_999_500_000)

	testing.IssueCoins(poolAddr, chain.NewCoins(chain.NewCoin("ugnot", 100_000_000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 100_000_000)))
	testing.SetRealm(testing.NewUserRealm(testDump))
	mustAbortContaining(t, "sixth position over the ceiling", "ceiling", func() {
		Mint(cross(cur), 1_000_000)
	})
	testing.SetOriginSend(nil)

	eq(t, "debt after refused sixth", totalDebtMicroWUSD, 4_999_500_000)
	eq(t, "supply equals debt", TotalSupply(), totalDebtMicroWUSD)
}

func TestMintSystemCeilingCountsOnlyNewDebt(cur realm, t *testing.T) {
	setupV2(cur, 2250, basePrice)

	for _, u := range []address{bob, carol, dave, erin} {
		mintAs(cur, u, 50_000_000_000, 990_000_000)
	}
	mintAs(cur, alice, 50_000_000_000, 900_000_000)
	eq(t, "debt before repeat mint", totalDebtMicroWUSD, 4_908_600_000)
	eq(t, "alice debt before repeat mint", DebtOf(alice), 909_000_000)

	// The new debt is 90.9 WUSD, taking the system to 4,999.5 and alice to
	// 999.9. Counting alice's existing 909 WUSD again would wrongly refuse it.
	mintAs(cur, alice, 100_000_000, 90_000_000)
	eq(t, "alice debt after repeat mint", DebtOf(alice), 999_900_000)
	eq(t, "system debt after repeat mint", totalDebtMicroWUSD, 4_999_500_000)
	eq(t, "supply equals debt after repeat mint", TotalSupply(), totalDebtMicroWUSD)

	mustAbortContaining(t, "another mint above the ceiling", "ceiling", func() {
		mintAs(cur, testDump, 50_000_000_000, 1_000_000)
	})
	testing.SetOriginSend(nil)
	eq(t, "debt unchanged after refusal", totalDebtMicroWUSD, 4_999_500_000)
}

// ---- gates ---------------------------------------------------------------

func TestMintPausedRefused(cur realm, t *testing.T) {
	setupV2(cur, 2500, basePrice)
	pauseAs(cur, alice, true)

	testing.IssueCoins(poolAddr, chain.NewCoins(chain.NewCoin("ugnot", 100_000_000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 100_000_000)))
	testing.SetRealm(testing.NewUserRealm(bob))
	mustAbortContaining(t, "mint while paused", "paused", func() {
		Mint(cross(cur), 1_000_000)
	})
	testing.SetOriginSend(nil)

	// Add collateral is an exit and stays open while paused.
	addCollateralAs(cur, bob, 100_000_000)
	eq(t, "collateral while paused", CollateralOf(bob), 100_000_000)
}

func TestFrozenFeedBlocksRiskButNotExits(cur realm, t *testing.T) {
	setupV2(cur, 3000, basePrice)
	mintAs(cur, bob, 100_000_000, 1_000_000)

	testing.SetHeight(3301) // 301 blocks later, no new submissions: frozen

	testing.IssueCoins(poolAddr, chain.NewCoins(chain.NewCoin("ugnot", 10_000_000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 10_000_000)))
	testing.SetRealm(testing.NewUserRealm(bob))
	mustAbortContaining(t, "mint while frozen", "frozen", func() {
		Mint(cross(cur), 1_000_000)
	})
	testing.SetOriginSend(nil)

	mustAbortContaining(t, "remove while frozen", "frozen", func() {
		removeAs(cur, bob, 1_000_000)
	})

	repayAs(cur, bob, 500_000) // WUSD repay needs no price
	eq(t, "debt after frozen repay", DebtOf(bob), 510_000)

	addCollateralAs(cur, bob, 10_000_000) // adds risk-free collateral
	eq(t, "collateral while frozen", CollateralOf(bob), 110_000_000)
}

// ---- repay ---------------------------------------------------------------

func TestRepayFeeFirstAndFullExit(cur realm, t *testing.T) {
	setupV2(cur, 3500, basePrice)
	mintAs(cur, bob, 1_000_000_000, 10_000_000) // 1,000 GNOT, 10 WUSD

	repayAs(cur, bob, 5_000_000)
	eq(t, "debt after half repay", DebtOf(bob), 5_100_000)
	_, principal, fee := PositionOf(bob)
	eq(t, "principal after half repay", principal, 5_100_000)
	eq(t, "fee after half repay", fee, 0)
	eq(t, "bob WUSD after half repay", BalanceOf(bob), 5_000_000)

	// The fee was minted to the reserve; move it so bob can repay in full.
	checkErr(ledger.Transfer(poolAddr, bob, 100_000))
	repayAs(cur, bob, 100_000_000) // overpayment is clamped to the debt
	eq(t, "debt after full repay", DebtOf(bob), 0)
	eq(t, "collateral remains", CollateralOf(bob), 1_000_000_000)
	eq(t, "supply after full repay", TotalSupply(), 0)

	removeAs(cur, bob, 1_000_000_000)
	eq(t, "collateral after exit", CollateralOf(bob), 0)
	if p := getPosition(bob); p != nil {
		t.Errorf("fully closed position still exists: %+v", p)
	}
	if got := banker.NewReadonlyBanker().GetCoin(bob, "ugnot"); got != 1_000_000_000 {
		t.Errorf("bob GNOT after exit: got %d, want %d", got, 1_000_000_000)
	}
}

func TestRemoveCollateralRules(cur realm, t *testing.T) {
	setupV2(cur, 4000, basePrice)
	mintAs(cur, carol, 100_000_000, 1_000_000) // $4.50 of GNOT, 1.01 debt

	mustAbortContaining(t, "remove 60 of 100 GNOT", "below 200 percent", func() {
		removeAs(cur, carol, 60_000_000)
	})
	mustAbortContaining(t, "remove all against debt", "below 200 percent", func() {
		removeAs(cur, carol, 100_000_000)
	})

	removeAs(cur, carol, 50_000_000)
	eq(t, "collateral after safe removal", CollateralOf(carol), 50_000_000)

	pauseAs(cur, alice, true)
	mustAbortContaining(t, "remove while paused", "paused", func() {
		removeAs(cur, carol, 1_000_000)
	})
	pauseAs(cur, alice, false)

	testing.SetHeight(4301) // frozen
	mustAbortContaining(t, "remove while frozen", "frozen", func() {
		removeAs(cur, carol, 1_000_000)
	})
	eq(t, "collateral unchanged", CollateralOf(carol), 50_000_000)
}

// ---- repay with GNOT -----------------------------------------------------

func TestRepayWithGNOTPartialAndRefund(cur realm, t *testing.T) {
	setupV2(cur, 5000, basePrice)
	mintAs(cur, bob, 1_000_000_000, 10_000_000)     // debt 10.1, reserve 0.1
	mintAs(cur, carol, 50_000_000_000, 500_000_000) // debt 505, fee 5
	mintAs(cur, dave, 50_000_000_000, 500_000_000)  // debt 505, fee 5

	// 111.111112 GNOT is exactly 5 WUSD at $0.045 (floored value).
	repayGnotAs(cur, bob, 111_111_112)
	eq(t, "debt after partial GNOT repay", DebtOf(bob), 5_100_000)
	eq(t, "reserve WUSD after partial", reserveWusdMicro, 5_100_000)
	eq(t, "reserve GNOT after partial", reserveGnotUgnot, 111_111_112)

	// 150 GNOT is worth 6.75 WUSD against 5.1 debt: full repay, refund rest.
	before := banker.NewReadonlyBanker().GetCoin(bob, "ugnot")
	repayGnotAs(cur, bob, 150_000_000)
	eq(t, "debt after full GNOT repay", DebtOf(bob), 0)
	eq(t, "reserve WUSD after full", reserveWusdMicro, 0)
	if reserveGnotUgnot != 111_111_112+113_333_334 {
		t.Errorf("reserve GNOT: got %d", reserveGnotUgnot)
	}
	if got := banker.NewReadonlyBanker().GetCoin(bob, "ugnot") - before; got != 36_666_666 {
		t.Errorf("refund: got %d, want %d", got, 36_666_666)
	}
	eq(t, "supply after GNOT repay", TotalSupply(), totalDebtMicroWUSD)
}

func TestRepayWithGNOTNeedsReserveAndFreshPrice(cur realm, t *testing.T) {
	setupV2(cur, 5500, basePrice)
	mintAs(cur, bob, 1_000_000_000, 10_000_000) // reserve 0.1 only

	mustAbortContaining(t, "repay beyond reserve", "reserve holds", func() {
		repayGnotAs(cur, bob, 150_000_000)
	})
	eq(t, "debt unchanged", DebtOf(bob), 10_100_000)

	testing.SetHeight(5801) // frozen
	mustAbortContaining(t, "GNOT repay while frozen", "frozen", func() {
		repayGnotAs(cur, bob, 1_000_000)
	})
	eq(t, "debt still unchanged", DebtOf(bob), 10_100_000)
}

// ---- inputs and callers --------------------------------------------------

func TestZeroAndNegativeRefused(cur realm, t *testing.T) {
	setupV2(cur, 6000, basePrice)
	mintAs(cur, bob, 1_000_000_000, 10_000_000)

	testing.SetRealm(testing.NewUserRealm(bob))
	mustAbortContaining(t, "mint zero", "amount must be", func() { Mint(cross(cur), 0) })
	mustAbortContaining(t, "mint negative", "amount must be", func() { Mint(cross(cur), -1) })

	testing.SetRealm(testing.NewUserRealm(bob))
	mustAbortContaining(t, "repay zero", "must be positive", func() { Repay(cross(cur), 0) })
	testing.SetRealm(testing.NewUserRealm(bob))
	mustAbortContaining(t, "repay negative", "must be positive", func() { Repay(cross(cur), -1) })

	testing.SetRealm(testing.NewUserRealm(bob))
	mustAbortContaining(t, "remove zero", "must be positive", func() {
		RemoveCollateral(cross(cur), 0)
	})
	testing.SetRealm(testing.NewUserRealm(bob))
	mustAbortContaining(t, "remove negative", "must be positive", func() {
		RemoveCollateral(cross(cur), -1)
	})
}

func TestRealmCallersRefused(cur realm, t *testing.T) {
	setupV2(cur, 6500, basePrice)
	foreign := testing.NewCodeRealm("gno.land/r/demo/defi/foo20")

	testing.SetRealm(foreign)
	mustAbortContaining(t, "mint via realm", "direct user call", func() { Mint(cross(cur), 1_000_000) })
	testing.SetRealm(foreign)
	mustAbortContaining(t, "repay via realm", "direct user call", func() { Repay(cross(cur), 1) })
	testing.SetRealm(foreign)
	mustAbortContaining(t, "add collateral via realm", "direct user call", func() {
		AddCollateral(cross(cur))
	})
	testing.SetRealm(foreign)
	mustAbortContaining(t, "remove collateral via realm", "direct user call", func() {
		RemoveCollateral(cross(cur), 1)
	})
	testing.SetRealm(foreign)
	mustAbortContaining(t, "GNOT repay via realm", "direct user call", func() {
		RepayWithGNOT(cross(cur))
	})
}
