package splittab

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
)

var (
	org   = address("g1organizer00000000000000000000000000000")
	alice = address("g1alice000000000000000000000000000000000")
	bob   = address("g1bob00000000000000000000000000000000000")
	carol = address("g1carol000000000000000000000000000000000")
)

func coins(n int64) chain.Coins { return chain.NewCoins(chain.NewCoin(denom, n)) }

func realmAddr(cur realm) address { return chain.PackageAddress("gno.land/r/g1et3v3nfhxuac9pwa4tt3zl474ax9qepp4d4vmh/splittab") }

func balance(a address) int64 {
	return banker.NewReadonlyBanker().GetCoin(a, denom)
}

// staging helpers: SetRealm + call in one frame (per testing docs).
func createAs(cur realm, from address, title string, total int64, shares, hours int) uint64 {
	testing.SetRealm(testing.NewUserRealm(from))
	testing.SetOriginSend(nil)
	return CreateSplit(cross(cur), title, total, shares, hours)
}

func payAs(cur realm, from address, id uint64, amount int64) {
	testing.SetRealm(testing.NewUserRealm(from))
	testing.SetOriginSend(coins(amount))
	testing.IssueCoins(realmAddr(cur), coins(amount))
	PayShare(cross(cur), id)
	testing.SetOriginSend(nil)
}

func withdrawAs(cur realm, from address, id uint64) {
	testing.SetRealm(testing.NewUserRealm(from))
	testing.SetOriginSend(nil)
	Withdraw(cross(cur), id)
}

func cancelAs(cur realm, from address, id uint64) {
	testing.SetRealm(testing.NewUserRealm(from))
	testing.SetOriginSend(nil)
	CancelSplit(cross(cur), id)
}

func refundAs(cur realm, from address, id uint64) {
	testing.SetRealm(testing.NewUserRealm(from))
	testing.SetOriginSend(nil)
	Refund(cross(cur), id)
}

func mustPanic(t *testing.T, name string, fn func()) {
	t.Helper()
	if revive(fn) == nil {
		t.Fatalf("%s: expected panic", name)
	}
}

func TestFullCycleWithdraw(cur realm, t *testing.T) {
	id := createAs(cur, org, "Dinner", 3000000, 3, 24)
	payAs(cur, alice, id, 1000000)
	payAs(cur, bob, id, 1000000)
	if HeldTotal() < 2000000 {
		t.Fatalf("held too low")
	}
	mustPanic(t, "withdraw before full", func() { withdrawAs(cur, org, id) })
	payAs(cur, carol, id, 1000000)
	before := balance(org)
	withdrawAs(cur, org, id)
	if got := balance(org) - before; got != 3000000 {
		t.Fatalf("organizer got %d want 3000000", got)
	}
	mustPanic(t, "double withdraw", func() { withdrawAs(cur, org, id) })
	mustPanic(t, "refund after paid", func() { refundAs(cur, alice, id) })
}

func TestValidation(cur realm, t *testing.T) {
	mustPanic(t, "uneven total", func() { createAs(cur, org, "X", 1000001, 3, 24) })
	mustPanic(t, "one share", func() { createAs(cur, org, "X", 1000000, 1, 24) })
	mustPanic(t, "empty title", func() { createAs(cur, org, " ", 2000000, 2, 24) })
	mustPanic(t, "bad hours", func() { createAs(cur, org, "X", 2000000, 2, 0) })
}

func TestPayGuards(cur realm, t *testing.T) {
	id := createAs(cur, org, "Guards", 2000000, 2, 24)
	mustPanic(t, "wrong amount", func() { payAs(cur, alice, id, 999999) })
	payAs(cur, alice, id, 1000000)
	mustPanic(t, "double pay", func() { payAs(cur, alice, id, 1000000) })
	mustPanic(t, "unknown split", func() { payAs(cur, bob, 999999, 1000000) })
}

func TestCancelRefund(cur realm, t *testing.T) {
	id := createAs(cur, org, "Cancel me", 4000000, 4, 24)
	payAs(cur, alice, id, 1000000)
	mustPanic(t, "refund before cancel", func() { refundAs(cur, alice, id) })
	mustPanic(t, "cancel by stranger", func() { cancelAs(cur, bob, id) })
	cancelAs(cur, org, id)
	mustPanic(t, "pay after cancel", func() { payAs(cur, bob, id, 1000000) })
	before := balance(alice)
	refundAs(cur, alice, id)
	if got := balance(alice) - before; got != 1000000 {
		t.Fatalf("refund got %d want 1000000", got)
	}
	mustPanic(t, "double refund", func() { refundAs(cur, alice, id) })
	mustPanic(t, "refund non-payer", func() { refundAs(cur, bob, id) })
}

func TestRender(cur realm, t *testing.T) {
	id := createAs(cur, org, "Render #test*", 2000000, 2, 24)
	board := Render("")
	if !strings.Contains(board, "SplitTab") {
		t.Fatalf("board missing title")
	}
	page := Render("1")
	_ = id
	if !strings.Contains(page, "Split #") {
		t.Fatalf("split page missing")
	}
	if Render("nope") == "" {
		t.Fatalf("unknown render empty")
	}
}
