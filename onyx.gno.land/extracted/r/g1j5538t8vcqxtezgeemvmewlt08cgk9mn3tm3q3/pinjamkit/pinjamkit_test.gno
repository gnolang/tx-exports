package pinjamkit

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
)

const (
	ownerAddr     = address("g1j5538t8vcqxtezgeemvmewlt08cgk9mn3tm3q3")
	borrowerAddr  = address("g10xz3jazxkfn9du698cmnjdgqguk0es0ltm008l")
	inspectorAddr = address("g1uf6y66cg6h06m37jkl3vjy5vvhfl3kv9s93e09")
	strangerAddr  = address("g1res2dch0hnv8u4nvqmeczed2paq2jyr89se7dw")

	hashA = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
	hashB = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

	deposit  = int64(5000000) // 5 GNOT
	dailyFee = int64(100000)  // 0.1 GNOT
)

var realmAddr = chain.PackageAddress("gno.land/r/g1j5538t8vcqxtezgeemvmewlt08cgk9mn3tm3q3/pinjamkit")

func balance(a address) int64 {
	return banker.NewReadonlyBanker().GetCoin(a, Denom)
}

func mustPanic(t *testing.T, label string, fn func()) {
	t.Helper()
	if revive(fn) == nil {
		t.Fatalf("%s: expected panic, got success", label)
	}
}

// Staging helpers: SetRealm only affects the frame that calls it, so each
// helper stages the caller and makes the crossing call in its own frame.

func registerAs(cur realm, who address) int {
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginSend(nil)
	return RegisterItem(cross(cur), "Cordless drill", "tools", hashA, deposit, dailyFee, 14, inspectorAddr)
}

func borrowAs(cur realm, who address, id, days int, attach int64) int64 {
	testing.SetRealm(testing.NewUserRealm(who))
	coins := chain.NewCoins(chain.NewCoin(Denom, attach))
	testing.IssueCoins(realmAddr, coins)
	testing.SetOriginSend(coins)
	due := Borrow(cross(cur), id, days)
	testing.SetOriginSend(nil)
	return due
}

func borrowBadAs(cur realm, who address, id, days int, attach int64) {
	testing.SetRealm(testing.NewUserRealm(who))
	if attach > 0 {
		testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, attach)))
	} else {
		testing.SetOriginSend(nil)
	}
	Borrow(cross(cur), id, days)
}

func returnAs(cur realm, who address, id int) {
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginSend(nil)
	MarkReturned(cross(cur), id, hashB)
}

func confirmAs(cur realm, who address, id int, claim int64) {
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginSend(nil)
	ConfirmReturn(cross(cur), id, claim)
}

func acceptAs(cur realm, who address, id int) {
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginSend(nil)
	AcceptDamage(cross(cur), id)
}

func resolveAs(cur realm, who address, id int, damage int64) {
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginSend(nil)
	ResolveDamage(cross(cur), id, damage)
}

func forfeitAs(cur realm, who address, id int) {
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginSend(nil)
	ForfeitOverdue(cross(cur), id)
}

func TestRegisterAndQuote(cur realm, t *testing.T) {
	id := registerAs(cur, ownerAddr)
	if !IsAvailable(id) {
		t.Fatalf("new item should be available")
	}
	total, dep, fee := Quote(id, 3)
	if dep != deposit || fee != 3*dailyFee || total != deposit+3*dailyFee {
		t.Fatalf("quote wrong: total=%d dep=%d fee=%d", total, dep, fee)
	}
	if !strings.Contains(ItemSummary(id), "status=available") {
		t.Fatalf("summary should show available: %s", ItemSummary(id))
	}
}

func TestRegisterValidation(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	testing.SetOriginSend(nil)
	mustPanic(t, "short name", func() {
		RegisterItem(cross(cur), "ab", "tools", hashA, deposit, dailyFee, 14, inspectorAddr)
	})
	mustPanic(t, "bad hash", func() {
		RegisterItem(cross(cur), "Cordless drill", "tools", "xyz", deposit, dailyFee, 14, inspectorAddr)
	})
	mustPanic(t, "inspector is owner", func() {
		RegisterItem(cross(cur), "Cordless drill", "tools", hashA, deposit, dailyFee, 14, ownerAddr)
	})
	mustPanic(t, "zero deposit", func() {
		RegisterItem(cross(cur), "Cordless drill", "tools", hashA, 0, dailyFee, 14, inspectorAddr)
	})
	mustPanic(t, "maxDays too big", func() {
		RegisterItem(cross(cur), "Cordless drill", "tools", hashA, deposit, dailyFee, 91, inspectorAddr)
	})
}

func TestCleanLoanSettlesExactly(cur realm, t *testing.T) {
	id := registerAs(cur, ownerAddr)
	heldBefore := HeldUgnot()
	ownerBefore := balance(ownerAddr)
	borrowerBefore := balance(borrowerAddr)

	due := borrowAs(cur, borrowerAddr, id, 3, deposit+3*dailyFee)
	if due <= 0 || IsAvailable(id) {
		t.Fatalf("loan should be active with a due time")
	}
	if HeldUgnot() != heldBefore+deposit+3*dailyFee {
		t.Fatalf("held should grow by deposit+fee")
	}
	returnAs(cur, borrowerAddr, id)
	confirmAs(cur, ownerAddr, id, 0)

	if !IsAvailable(id) {
		t.Fatalf("item should be available again after clean return")
	}
	if HeldUgnot() != heldBefore {
		t.Fatalf("held should return to baseline, got %d want %d", HeldUgnot(), heldBefore)
	}
	if got := balance(ownerAddr) - ownerBefore; got != 3*dailyFee {
		t.Fatalf("owner should earn the fee only, got %d", got)
	}
	if got := balance(borrowerAddr) - borrowerBefore; got != deposit {
		t.Fatalf("borrower should be refunded the full deposit, got %d", got)
	}
}

func TestBorrowRejectsWrongPaymentAndCallers(cur realm, t *testing.T) {
	id := registerAs(cur, ownerAddr)
	mustPanic(t, "underpayment", func() { borrowBadAs(cur, borrowerAddr, id, 3, deposit) })
	mustPanic(t, "overpayment", func() { borrowBadAs(cur, borrowerAddr, id, 3, deposit+3*dailyFee+1) })
	mustPanic(t, "no coins", func() { borrowBadAs(cur, borrowerAddr, id, 3, 0) })
	mustPanic(t, "owner borrowing own item", func() {
		borrowBadAs(cur, ownerAddr, id, 3, deposit+3*dailyFee)
	})
	mustPanic(t, "inspector borrowing", func() {
		borrowBadAs(cur, inspectorAddr, id, 3, deposit+3*dailyFee)
	})
	mustPanic(t, "too many days", func() {
		borrowBadAs(cur, borrowerAddr, id, 15, deposit+15*dailyFee)
	})
	if !IsAvailable(id) {
		t.Fatalf("failed borrows must not change availability")
	}
}

func TestDoubleBorrowRejected(cur realm, t *testing.T) {
	id := registerAs(cur, ownerAddr)
	borrowAs(cur, borrowerAddr, id, 2, deposit+2*dailyFee)
	mustPanic(t, "second borrow while on loan", func() {
		borrowBadAs(cur, strangerAddr, id, 2, deposit+2*dailyFee)
	})
	returnAs(cur, borrowerAddr, id)
	confirmAs(cur, ownerAddr, id, 0)
}

func TestLateFeeDeductedFromDeposit(cur realm, t *testing.T) {
	id := registerAs(cur, ownerAddr)
	ownerBefore := balance(ownerAddr)
	borrowerBefore := balance(borrowerAddr)
	borrowAs(cur, borrowerAddr, id, 1, deposit+dailyFee)
	// Advance ~2.5 days: 1 day loan + 1.5 days late => 2 started late days.
	testing.SkipHeights(2*17280 + 8640)
	returnAs(cur, borrowerAddr, id)
	confirmAs(cur, ownerAddr, id, 0)
	if got := balance(ownerAddr) - ownerBefore; got != dailyFee+2*dailyFee {
		t.Fatalf("owner should get fee + 2 late days, got %d", got)
	}
	if got := balance(borrowerAddr) - borrowerBefore; got != deposit-2*dailyFee {
		t.Fatalf("borrower refund should be deposit - 2 late days, got %d", got)
	}
	_, _, lateReturns, totalLate, _, _, _ := HistoryOf(borrowerAddr)
	if lateReturns < 1 || totalLate < 2 {
		t.Fatalf("history should record the late return")
	}
}

func TestDamageDisputeInspectorResolves(cur realm, t *testing.T) {
	id := registerAs(cur, ownerAddr)
	ownerBefore := balance(ownerAddr)
	borrowerBefore := balance(borrowerAddr)
	borrowAs(cur, borrowerAddr, id, 2, deposit+2*dailyFee)
	returnAs(cur, borrowerAddr, id)
	confirmAs(cur, ownerAddr, id, 2000000) // claim 2 GNOT
	if IsAvailable(id) {
		t.Fatalf("disputed item must not be available")
	}
	mustPanic(t, "stranger resolving", func() { resolveAs(cur, strangerAddr, id, 1000000) })
	mustPanic(t, "owner resolving own claim", func() { resolveAs(cur, ownerAddr, id, 1000000) })
	mustPanic(t, "inspector above claim", func() { resolveAs(cur, inspectorAddr, id, 2000001) })
	resolveAs(cur, inspectorAddr, id, 1200000)
	if got := balance(ownerAddr) - ownerBefore; got != 2*dailyFee+1200000 {
		t.Fatalf("owner payout wrong: %d", got)
	}
	if got := balance(borrowerAddr) - borrowerBefore; got != deposit-1200000 {
		t.Fatalf("borrower refund wrong: %d", got)
	}
	if !IsAvailable(id) {
		t.Fatalf("item should be available after resolution")
	}
}

func TestDamageBorrowerAccepts(cur realm, t *testing.T) {
	id := registerAs(cur, ownerAddr)
	ownerBefore := balance(ownerAddr)
	borrowAs(cur, borrowerAddr, id, 1, deposit+dailyFee)
	returnAs(cur, borrowerAddr, id)
	confirmAs(cur, ownerAddr, id, deposit) // claim the whole deposit
	mustPanic(t, "stranger accepting", func() { acceptAs(cur, strangerAddr, id) })
	acceptAs(cur, borrowerAddr, id)
	if got := balance(ownerAddr) - ownerBefore; got != dailyFee+deposit {
		t.Fatalf("owner should get fee + full deposit, got %d", got)
	}
}

func TestOnlyPartiesCanAct(cur realm, t *testing.T) {
	id := registerAs(cur, ownerAddr)
	borrowAs(cur, borrowerAddr, id, 2, deposit+2*dailyFee)
	mustPanic(t, "stranger marking return", func() { returnAs(cur, strangerAddr, id) })
	mustPanic(t, "owner confirming before return", func() { confirmAs(cur, ownerAddr, id, 0) })
	returnAs(cur, borrowerAddr, id)
	mustPanic(t, "borrower confirming own return", func() { confirmAs(cur, borrowerAddr, id, 0) })
	mustPanic(t, "claim above deposit", func() { confirmAs(cur, ownerAddr, id, deposit+1) })
	confirmAs(cur, ownerAddr, id, 0)
}

func TestForfeitAfterGrace(cur realm, t *testing.T) {
	id := registerAs(cur, ownerAddr)
	ownerBefore := balance(ownerAddr)
	heldBefore := HeldUgnot()
	borrowAs(cur, borrowerAddr, id, 1, deposit+dailyFee)
	mustPanic(t, "forfeit during grace", func() { forfeitAs(cur, ownerAddr, id) })
	// 1 day loan + 7 days grace + 1 hour.
	testing.SkipHeights(8*17280 + 720)
	mustPanic(t, "borrower forfeiting", func() { forfeitAs(cur, borrowerAddr, id) })
	forfeitAs(cur, ownerAddr, id)
	if got := balance(ownerAddr) - ownerBefore; got != deposit+dailyFee {
		t.Fatalf("owner should receive deposit+fee, got %d", got)
	}
	if HeldUgnot() != heldBefore {
		t.Fatalf("held should return to baseline after forfeit")
	}
	if IsAvailable(id) {
		t.Fatalf("lost item must never be available again")
	}
	_, _, _, _, _, lost, _ := HistoryOf(borrowerAddr)
	if lost < 1 {
		t.Fatalf("history should record the lost item")
	}
}

func TestRetireAndUpdateTerms(cur realm, t *testing.T) {
	id := registerAs(cur, ownerAddr)
	testing.SetRealm(testing.NewUserRealm(strangerAddr))
	testing.SetOriginSend(nil)
	mustPanic(t, "stranger updating terms", func() {
		UpdateTerms(cross(cur), id, deposit, dailyFee, 7, inspectorAddr)
	})
	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	testing.SetOriginSend(nil)
	UpdateTerms(cross(cur), id, deposit*2, dailyFee*2, 7, inspectorAddr)
	total, dep, fee := Quote(id, 2)
	if dep != deposit*2 || fee != 4*dailyFee || total != dep+fee {
		t.Fatalf("updated terms not reflected in quote")
	}
	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	testing.SetOriginSend(nil)
	RetireItem(cross(cur), id)
	if IsAvailable(id) {
		t.Fatalf("retired item must not be available")
	}
	mustPanic(t, "borrowing retired item", func() {
		borrowBadAs(cur, borrowerAddr, id, 1, deposit*2+2*dailyFee)
	})
}

func TestNonPayableRejectsCoins(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, 1)))
	mustPanic(t, "register with coins attached", func() {
		RegisterItem(cross(cur), "Projector", "av", hashA, deposit, dailyFee, 14, inspectorAddr)
	})
	testing.SetOriginSend(nil)
}

func TestRenderShowsItems(cur realm, t *testing.T) {
	id := registerAs(cur, ownerAddr)
	home := Render("")
	if !strings.Contains(home, "PinjamKit") || !strings.Contains(home, "Cordless drill") {
		t.Fatalf("home render missing item")
	}
	page := Render("item/" + strings.TrimSpace(strings.Repeat("", 0)) + itoa(id))
	if !strings.Contains(page, "available") {
		t.Fatalf("item render missing status")
	}
	if !strings.Contains(Render("item/99999"), "No such item") {
		t.Fatalf("unknown item should render a notice")
	}
}

func itoa(n int) string {
	if n == 0 {
		return "0"
	}
	s := ""
	for n > 0 {
		s = string(rune('0'+n%10)) + s
		n /= 10
	}
	return s
}
