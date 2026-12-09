package demo3

import (
	"chain"
	"math/bits"
	"strings"
	"testing"
)

func priceDecreased(oldAssets, oldShares, newAssets, newShares uint64) bool {
	oldHi, oldLo := bits.Mul64(oldAssets+SavingsVirtualOffset, newShares+SavingsVirtualOffset)
	newHi, newLo := bits.Mul64(newAssets+SavingsVirtualOffset, oldShares+SavingsVirtualOffset)
	return newHi < oldHi || (newHi == oldHi && newLo < oldLo)
}

func assertSavings(t *testing.T) {
	shares := uint64(0)
	for i := 0; i < savingsShares.Size(); i++ {
		_, v := savingsShares.GetByIndex(i)
		shares += v.(uint64)
	}
	if shares != totalSavingsShares || assetsForShares(totalSavingsShares, SavingsAssets(), totalSavingsShares) > SavingsAssets() {
		t.Fatal("savings claims exceed vault custody")
	}
	assertCustody(t)
}

func TestSavings_pure_conversions_round_against_depositor_and_withdrawer(t *testing.T) {
	if assetsForShares(maxAmount, maxAmount, maxAmount) != maxAmount {
		t.Fatal("virtual offset must not block a representable withdrawal")
	}

	if sharesForDeposit(1000001, 2000000, 1000000) != 666667 {
		t.Fatal("deposit must floor shares")
	}
	if assetsForShares(1, 1000001, 1000000) != 1 {
		t.Fatal("withdraw must floor assets")
	}
	if sharesForDeposit(1, 1000000, 0) != 0 {
		t.Fatal("tiny inflated deposit")
	}
	if sharesForDeposit(1000000, 0, 0) != 1000000 || assetsForShares(1000000, 1000000, 1000000) != 1000000 {
		t.Fatal("virtual offset initial conversion")
	}
}

func savingsSequence(cur realm, t *testing.T) {
	fixture(cross(cur))
	testing.SetRealm(testing.NewUserRealm(alice))
	fundNative(10000000000)
	OpenTrove(cross(cur), 1000000000)
	testing.SetRealm(testing.NewUserRealm(bob))
	fundNative(5000000000)
	OpenTrove(cross(cur), 500000000)
	seed := uint64(68137)
	users := []address{alice, bob}
	for step := 0; step < 120; step++ {
		oldAssets, oldShares := SavingsAssets(), totalSavingsShares
		who := users[nextRandom(&seed)%2]
		testing.SetRealm(testing.NewUserRealm(who))
		testing.SetOriginSend(chain.Coins{})
		switch nextRandom(&seed) % 5 {
		case 0:
			DepositSavings(cross(cur), 1000000+nextRandom(&seed)%1000000)
		case 1:
			shares := SavingsSharesOf(who)
			if shares > 0 {
				WithdrawSavings(cross(cur), shares/2+1)
			}
		case 2:
			Borrow(cross(cur), 10000+nextRandom(&seed)%10000)
		case 3:
			Repay(cross(cur), 1000)
		case 4:
			Transfer(cross(cur), savingsAddress, 1000)
		}
		if priceDecreased(oldAssets, oldShares, SavingsAssets(), totalSavingsShares) {
			t.Fatalf("INV-5 share price decreased at step %d", step)
		}
		assertSavings(t)
	}
}

func TestINV5_savings_share_price_never_decreases_over_seeded_operations(cur realm, t *testing.T) {
	savingsSequence(cross(cur), t)
}

func TestT06_first_depositor_inflation_attack_cannot_profit_or_steal_victim_assets(cur realm, t *testing.T) {
	fixture(cross(cur))
	testing.SetRealm(testing.NewUserRealm(alice))
	fundNative(1000000000)
	OpenTrove(cross(cur), 100000000)
	testing.SetRealm(testing.NewUserRealm(bob))
	fundNative(1000000000)
	OpenTrove(cross(cur), 100000000)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	before := BalanceOf(alice)
	attackShares := DepositSavings(cross(cur), 2)
	Transfer(cross(cur), savingsAddress, 50000000)
	testing.SetRealm(testing.NewUserRealm(bob))
	victimBefore := BalanceOf(bob)
	expect(t, ErrAmountZero, func() { DepositSavings(cross(cur), 1) })
	if BalanceOf(bob) != victimBefore {
		t.Fatal("zero-share deposit stole victim IMD")
	}
	victimShares := DepositSavings(cross(cur), 1000000)
	if victimShares == 0 {
		t.Fatal("victim got no shares")
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	WithdrawSavings(cross(cur), attackShares)
	if BalanceOf(alice) > before {
		t.Fatal("inflation attacker profited")
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	recovered := WithdrawSavings(cross(cur), victimShares)
	if recovered > 1000000 || recovered+100 < 1000000 {
		t.Fatal("withdraw rounding favoured user")
	}
	assertSavings(t)
}

func TestINV7_savings_and_SP_actions_change_only_the_callers_position(cur realm, t *testing.T) {
	fixture(cross(cur))
	testing.SetRealm(testing.NewUserRealm(alice))
	fundNative(1000000000)
	OpenTrove(cross(cur), 100000000)
	testing.SetOriginSend(chain.Coins{})
	DepositSavings(cross(cur), 10000000)
	DepositSP(cross(cur), 10000000)
	Transfer(cross(cur), bob, 10000000)
	aliceShares, aliceDeposit := SavingsSharesOf(alice), SPDepositOf(alice)
	seed := uint64(173)
	for step := 0; step < 40; step++ {
		testing.SetRealm(testing.NewUserRealm(bob))
		switch nextRandom(&seed) % 4 {
		case 0:
			expect(t, ErrInsufficientIMD, func() { WithdrawSavings(cross(cur), aliceShares) })
		case 1:
			expect(t, ErrAmountZero, func() { WithdrawSP(cross(cur), aliceDeposit) })
		case 2:
			expect(t, ErrAmountZero, func() { ClaimSPGains(cross(cur)) })
		case 3:
			DepositSavings(cross(cur), 100)
			WithdrawSavings(cross(cur), SavingsSharesOf(bob))
		}
		if SavingsSharesOf(alice) != aliceShares || SPDepositOf(alice) != aliceDeposit {
			t.Fatal("INV-7 another caller changed position")
		}
		assertSavings(t)
	}
	priceSource = testFeed{0, false}
	DepositSavings(cross(cur), 100000)
	WithdrawSavings(cross(cur), SavingsSharesOf(bob))
	DepositSP(cross(cur), 100000)
	WithdrawSP(cross(cur), 100000)
	assertSavings(t)
}

func TestINV4_only_borrow_mints_and_only_repay_close_redeem_offset_burn_IMD(cur realm, t *testing.T) {
	fixture(cross(cur))
	testing.SetRealm(testing.NewUserRealm(alice))
	fundNative(10000000000)
	OpenTrove(cross(cur), 1000000000)
	testing.SetRealm(testing.NewUserRealm(bob))
	fundNative(5000000000)
	OpenTrove(cross(cur), 500000000)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	DepositSP(cross(cur), 500000000)
	seed := uint64(67129)
	for step := 0; step < 100; step++ {
		testing.SetRealm(testing.NewUserRealm(alice))
		testing.SetOriginSend(chain.Coins{})
		before := TotalSupply()
		expected := before
		switch nextRandom(&seed) % 9 {
		case 0:
			Borrow(cross(cur), 100000)
			expected += 100500
		case 1:
			Repay(cross(cur), 100000)
			expected -= 100000
		case 2:
			DepositSavings(cross(cur), 100000)
		case 3:
			if SavingsSharesOf(alice) > 0 {
				WithdrawSavings(cross(cur), SavingsSharesOf(alice)/2+1)
			}
		case 4:
			Transfer(cross(cur), bob, 1)
		case 5:
			DepositSP(cross(cur), 10000)
		case 6:
			expected -= Redeem(cross(cur), 100000, 50)
		case 7:
			priceSource = testFeed{100000000, true}
			testing.SetRealm(testing.NewUserRealm(carol))
			fundNative(20000000)
			OpenTrove(cross(cur), 10000000)
			expected += 10550000
			testing.SetOriginSend(chain.Coins{})
			priceSource = testFeed{50000000, true}
			Liquidate(cross(cur), carol)
			expected -= 10550000
		case 8:
			Transfer(cross(cur), carol, 50000)
			priceSource = testFeed{100000000, true}
			testing.SetRealm(testing.NewUserRealm(carol))
			fundNative(20000000)
			OpenTrove(cross(cur), 10000000)
			testing.SetOriginSend(chain.Coins{})
			CloseTrove(cross(cur))
		}
		if TotalSupply() != expected {
			t.Fatalf("INV-4 unexpected IMD mint/burn at step %d", step)
		}
		assertSavings(t)
	}
}

func TestNativeCustody_unsolicited_transfers_are_visible_as_dust(cur realm, t *testing.T) {
	fixture(cross(cur))
	testing.IssueCoins(realmAddress, chain.Coins{{"ugnot", 123}})
	bank, assigned, dust := NativeCustody()
	if bank != 123 || assigned != 0 || dust != 123 {
		t.Fatal("unattributed GNOT must remain dust")
	}
}

func TestSavings_realised_annualised_rate_uses_share_price_and_elapsed_blocks(t *testing.T) {
	if _, ok := savingsRateBps(1100000, 22599); ok {
		t.Fatal("rate must wait for 22,600 blocks of history")
	}
	if rate, ok := savingsRateBps(1100000, 22600); !ok || rate != 365000 {
		t.Fatal("10% share-price increase over one estimated day must annualise simply")
	}
	if rate, ok := savingsRateBps(1100000, SavingsBlocksPerYear); !ok || rate != 1000 {
		t.Fatal("one year at 10% share-price change must report 10%")
	}
	if rate, ok := savingsRateBps(1000000, SavingsBlocksPerYear); !ok || rate != 0 {
		t.Fatal("unchanged share price must show zero")
	}
	if rate, ok := savingsRateBps(1100001, SavingsBlocksPerYear); !ok || rate != 1000 {
		t.Fatal("rate rounds down")
	}
	if rate, ok := savingsRateBps(1100000, maxAmount); !ok || rate != 0 {
		t.Fatal("long history must not overflow a denominator")
	}
	if _, ok := savingsRateBps(maxAmount, SavingsMinHistoryBlocks); ok {
		t.Fatal("unrepresentable display rate must be unavailable")
	}
}

func TestSavings_page_shows_fees_share_price_and_history_from_launch(cur realm, t *testing.T) {
	fixture(cross(cur))
	if SavingsSharePrice() != 1000000 || SavingsTotalFees() != 0 {
		t.Fatal("launch share price must be one with zero fees")
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	fundNative(1000000000)
	OpenTrove(cross(cur), 100000000)
	testing.SetOriginSend(chain.Coins{})
	DepositSavings(cross(cur), 10000000)
	Borrow(cross(cur), 1000000)
	fees := SavingsTotalFees()
	if fees != 505000 {
		t.Fatal("opening and borrowing fees must accrue cumulatively")
	}
	Transfer(cross(cur), savingsAddress, 1000000)
	WithdrawSavings(cross(cur), SavingsSharesOf(alice)/2)
	if SavingsTotalFees() != fees {
		t.Fatal("donations and withdrawals must not change cumulative fees")
	}
	testing.SetHeight(22699)
	page := Render(":savings")
	if !strings.Contains(page, "not enough history") || !strings.Contains(page, "Total fees to savers (micro-IMD): 505000") || !strings.Contains(page, "Share price") {
		t.Fatal("savings page must show share price, cumulative fees and insufficient history since launch")
	}
	testing.SetHeight(22700)
	page = Render(":savings")
	if strings.Contains(page, "not enough history") || !strings.Contains(page, "% (realised, not a promise)") || !strings.Contains(page, "22,600 blocks/day") {
		t.Fatal("savings page must disclose realised rate and block-time assumption at threshold")
	}
	assertSavings(t)
}
