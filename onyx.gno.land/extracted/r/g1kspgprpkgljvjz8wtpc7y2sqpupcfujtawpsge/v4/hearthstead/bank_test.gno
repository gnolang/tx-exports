package hearthstead

import (
	"strings"
	"testing"
	"time"
)

func TestBankDepositLoanAndFees(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	testing.SetRealm(testing.NewUserRealm(bob))
	Join(cross(cur), "Bob")
	villagers[alice].Res[Gold] = 200
	villagers[bob].Res[Gold] = 10

	testing.SetRealm(testing.NewUserRealm(bob))
	mustAbort(t, "only has 0 gold", func() { Borrow(cross(cur), 10) })

	testing.SetRealm(testing.NewUserRealm(alice))
	eq(t, "first shares", Deposit(cross(cur), 100), 100)
	eq(t, "vault", bankCash, 100)

	testing.SetRealm(testing.NewUserRealm(bob))
	mustAbort(t, "borrow up to 20", func() { Borrow(cross(cur), 50) })
	Borrow(cross(cur), 20)
	eq(t, "bob got the loan", villagers[bob].Res[Gold], 30)
	eq(t, "lent out", bankLent, 20)
	mustAbort(t, "repay your loan", func() { Borrow(cross(cur), 5) })

	// part payment, then the rest: 20 + 2 fee
	eq(t, "left after 10", Repay(cross(cur), 10), 12)
	eq(t, "paid in full", Repay(cross(cur), 0), 0)
	eq(t, "bob paid 22", villagers[bob].Res[Gold], 8)
	eq(t, "nothing lent", bankLent, 0)
	eq(t, "fee kept", bankFeesEver, 2)

	// Alice's 100 shares are now worth 102 gold
	testing.SetRealm(testing.NewUserRealm(alice))
	eq(t, "share value", shareGold(bankHolders[alice]), 102)
	mustAbort(t, "worth 102", func() { Withdraw(cross(cur), 103) })
	Withdraw(cross(cur), 102)
	eq(t, "alice back", villagers[alice].Res[Gold], 202)
	eq(t, "vault empty", bankCash, 0)
	eq(t, "no shares", bankShares, 0)
}

func TestLateLoanBlocksMarketAndShowsInLedger(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	give(alice, Bundle{Gold: 100})
	Deposit(cross(cur), 100)
	testing.SetRealm(testing.NewUserRealm(bob))
	Join(cross(cur), "Bob")
	Borrow(cross(cur), 20)
	if isDebtor(bob, time.Now()) {
		t.Fatal("not late yet")
	}
	skip(LoanDays*24*time.Hour + 2*time.Hour)
	now := time.Now()
	if !isDebtor(bob, now) {
		t.Fatal("bob should be late")
	}
	eq(t, "owed with one late day", owed(loans[bob], now), 20+2+20*2/100)
	hx, hy := homeTile()
	buildNow(Market, hx+2, hy)
	place(bob, hx, hy)
	give(bob, Bundle{Wood: 50})
	mustAbort(t, "loan is overdue", func() { Swap(cross(cur), "wood", "stone", 10) })
	if !strings.Contains(renderLedger(now), "**Bob** owes") {
		t.Fatal("the ledger should name the debtor")
	}
	// late fees stop growing at 30%
	skip(40 * 24 * time.Hour)
	eq(t, "late fee cap", owed(loans[bob], time.Now()), 20+2+6)
	give(bob, Bundle{Gold: 100})
	Repay(cross(cur), 0)
	if strings.Contains(renderLedger(time.Now()), "**Bob** owes") {
		t.Fatal("a paid debt leaves the ledger")
	}
}

func TestCarveTheLedger(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	villagers[alice].Res[Gold] = 10
	mustAbort(t, "3-140 plain ASCII", func() { Carve(cross(cur), "<b>") })
	Carve(cross(cur), "We relit the mill today.")
	eq(t, "cost to treasury", treasury[Gold], CarveCost)
	mustAbort(t, "one line a day", func() { Carve(cross(cur), "And again.") })
	if !strings.Contains(renderLedger(time.Now()), "We relit the mill today.") {
		t.Fatal("the line should be on the ledger page")
	}
	skip(24 * time.Hour)
	Carve(cross(cur), "Snow on the pass.")
	eq(t, "two lines", carvedEver, 2)
	if !strings.HasPrefix(chronicleJSON(1), `{"ever":2,"lines":[{"name":"Alice"`) || !strings.Contains(chronicleJSON(1), "Snow on the pass.") {
		t.Fatal("newest line first: " + chronicleJSON(1))
	}
}
