package bonbook

import (
	"chain"
	"testing"
)

// Test actors: arbitrary valid bech32 addresses, test-only, no real funds.
var (
	keeper   = address("g10an7606vfz45mwy8yvp2qtzahkzyxvlqsp2hpu")
	customer = address("g1cyauqdt983xpgjeg3hjxrc957dpwc9y4e80zl7")
	stranger = address("g1fxtju7hwpkcxx8ku9yuqmfd8k0quxtrxd54w8s")
)

func reset() {
	shops = nil
	tabs = nil
	receipts = nil
	head = "bonbook-genesis"
	testing.SetOriginSend(nil)
}

func asUser(cur realm, a address) {
	testing.SetRealm(testing.NewUserRealm(a))
	testing.SetOriginSend(nil)
}

func openAs(cur realm, a address, name string) int {
	testing.SetRealm(testing.NewUserRealm(a))
	testing.SetOriginSend(nil)
	return OpenShop(cross(cur), name)
}

func proposeAs(cur realm, a address, shopID int, cust address, item string, amount, due int64) int {
	testing.SetRealm(testing.NewUserRealm(a))
	testing.SetOriginSend(nil)
	return ProposeTab(cross(cur), shopID, cust, item, amount, due)
}

func acceptAs(cur realm, a address, tabID int) {
	testing.SetRealm(testing.NewUserRealm(a))
	testing.SetOriginSend(nil)
	AcceptTab(cross(cur), tabID)
}

func repayAs(cur realm, a address, tabID int, amount int64) {
	testing.SetRealm(testing.NewUserRealm(a))
	coins := chain.NewCoins(chain.NewCoin(Denom, amount))
	testing.IssueCoins(chain.PackageAddress("gno.land/r/g1qakfkf75euk0jyfng9q0gtjmz92v0g7rqc2s05/bonbook"), coins)
	testing.SetOriginSend(coins)
	Repay(cross(cur), tabID)
	testing.SetOriginSend(nil)
}

func mustPanic(cur realm, t *testing.T, label string, fn func()) {
	t.Helper()
	// revive() catches cross-realm aborts that recover() cannot.
	if revive(fn) == nil {
		t.Fatalf("%s: expected panic", label)
	}
}

func TestTwoSignaturesAndSettle(cur realm, t *testing.T) {
	reset()
	shop := openAs(cur, keeper, "Warung Bu Sari")
	tab := proposeAs(cur, keeper, shop, customer, "rice 5kg + eggs", 400_000, 1000)
	if TabState(tab) != "PROPOSED" {
		t.Fatalf("state = %s", TabState(tab))
	}
	if Outstanding(customer) != 0 {
		t.Fatalf("proposed tab must not be debt yet")
	}
	acceptAs(cur, customer, tab)
	if Outstanding(customer) != 400_000 {
		t.Fatalf("outstanding = %d", Outstanding(customer))
	}
	repayAs(cur, customer, tab, 150_000)
	if TabState(tab) != "ACTIVE" || Outstanding(customer) != 250_000 {
		t.Fatalf("partial repay failed: %s %d", TabState(tab), Outstanding(customer))
	}
	repayAs(cur, customer, tab, 999_999) // overpay: excess refunded, tab settles
	if TabState(tab) != "SETTLED" {
		t.Fatalf("state = %s", TabState(tab))
	}
	if CreditLimit(customer) != BaseLimit+StepLimit {
		t.Fatalf("limit after one settle = %d", CreditLimit(customer))
	}
}

func TestShopCannotInventDebt(cur realm, t *testing.T) {
	reset()
	shop := openAs(cur, keeper, "Warung A")
	tab := proposeAs(cur, keeper, shop, customer, "coffee", 100_000, 1000)
	asUser(cur, keeper)
	mustPanic(cur, t, "keeper accepts own proposal", func() { AcceptTab(cross(cur), tab) })
	asUser(cur, stranger)
	mustPanic(cur, t, "stranger accepts", func() { AcceptTab(cross(cur), tab) })
	mustPanic(cur, t, "stranger proposes for shop", func() {
		ProposeTab(cross(cur), shop, customer, "x", 100_000, 1000)
	})
}

func TestLimitEnforcedAtAccept(cur realm, t *testing.T) {
	reset()
	shop := openAs(cur, keeper, "Warung B")
	big := proposeAs(cur, keeper, shop, customer, "whole shelf", BaseLimit+1, 1000)
	asUser(cur, customer)
	mustPanic(cur, t, "accept above limit", func() { AcceptTab(cross(cur), big) })
	ok := proposeAs(cur, keeper, shop, customer, "noodles", BaseLimit, 1000)
	acceptAs(cur, customer, ok)
	if Headroom(customer) != 0 {
		t.Fatalf("headroom = %d", Headroom(customer))
	}
}

func TestLateFreezesCredit(cur realm, t *testing.T) {
	reset()
	shop := openAs(cur, keeper, "Warung C")
	tab := proposeAs(cur, keeper, shop, customer, "sugar", 200_000, 100)
	acceptAs(cur, customer, tab)
	testing.SkipHeights(101)
	asUser(cur, stranger)
	MarkLate(cross(cur), tab)
	if TabState(tab) != "LATE" || CreditLimit(customer) != 0 {
		t.Fatalf("late freeze failed: %s limit=%d", TabState(tab), CreditLimit(customer))
	}
	repayAs(cur, customer, tab, 200_000)
	if TabState(tab) != "SETTLED_LATE" {
		t.Fatalf("state = %s", TabState(tab))
	}
	if CreditLimit(customer) != BaseLimit+StepLimit {
		t.Fatalf("credit should unfreeze after late settle, limit=%d", CreditLimit(customer))
	}
}

func TestCancelOnlyBeforeAccept(cur realm, t *testing.T) {
	reset()
	shop := openAs(cur, keeper, "Warung D")
	tab := proposeAs(cur, keeper, shop, customer, "tea", 50_000, 1000)
	asUser(cur, customer)
	CancelTab(cross(cur), tab)
	if TabState(tab) != "CANCELLED" {
		t.Fatalf("state = %s", TabState(tab))
	}
	tab2 := proposeAs(cur, keeper, shop, customer, "tea", 50_000, 1000)
	acceptAs(cur, customer, tab2)
	asUser(cur, keeper)
	mustPanic(cur, t, "cancel accepted tab", func() { CancelTab(cross(cur), tab2) })
}

func TestReceiptChainMoves(cur realm, t *testing.T) {
	reset()
	before := Head()
	shop := openAs(cur, keeper, "Warung E")
	tab := proposeAs(cur, keeper, shop, customer, "milk", 10_000, 1000)
	acceptAs(cur, customer, tab)
	if Head() == before || len(receipts) != 3 {
		t.Fatalf("receipt chain did not record every step: %d", len(receipts))
	}
	if Render("") == "" || Render("shop/1") == "" || Render("tab/1") == "" {
		t.Fatalf("render routes empty")
	}
}

func TestRejectWithReason(cur realm, t *testing.T) {
	reset()
	shop := openAs(cur, keeper, "Warung F")
	tab := proposeAs(cur, keeper, shop, customer, "wrong item", 10_000, 1000)
	testing.SetRealm(testing.NewUserRealm(customer))
	testing.SetOriginSend(nil)
	RejectTab(cross(cur), tab, "never ordered this")
	if TabState(tab) != "REJECTED" || Outstanding(customer) != 0 {
		t.Fatalf("reject failed: %s", TabState(tab))
	}
}

func TestProposalExpires(cur realm, t *testing.T) {
	reset()
	shop := openAs(cur, keeper, "Warung G")
	tab := proposeAs(cur, keeper, shop, customer, "old line", 10_000, 100)
	testing.SkipHeights(101)
	asUser(cur, customer)
	mustPanic(cur, t, "accept expired proposal", func() { AcceptTab(cross(cur), tab) })
}

func TestAntiFarmingLimitCap(cur realm, t *testing.T) {
	reset()
	shop := openAs(cur, keeper, "Warung H")
	for i := 0; i < 3; i++ {
		tab := proposeAs(cur, keeper, shop, customer, "loop", 10_000, 1000)
		acceptAs(cur, customer, tab)
		repayAs(cur, customer, tab, 10_000)
	}
	if SettledCount(customer) != 3 || EffectiveSettled(customer) != 2 {
		t.Fatalf("settled=%d effective=%d", SettledCount(customer), EffectiveSettled(customer))
	}
	if CreditLimit(customer) != BaseLimit+2*StepLimit {
		t.Fatalf("same-shop farming inflated limit: %d", CreditLimit(customer))
	}
	if !VerifyReceipt(1, tabs[0].Receipt) || VerifyReceipt(1, "forged") {
		t.Fatalf("receipt verification broken")
	}
}
