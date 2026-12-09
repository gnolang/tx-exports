package meter

import "testing"

const (
	alice address = "g1alice"
	bob   address = "g1bob"
	agent address = "g1agent"
	prov  address = "g1provider"
)

func mk(t *testing.T, fee int64) *Ledger {
	l, err := New(fee)
	if err != nil {
		t.Fatal(err)
	}
	return l
}

func wantErr(t *testing.T, got, want error) {
	t.Helper()
	if got != want {
		t.Fatalf("got %v, want %v", got, want)
	}
}

func TestBadFee(t *testing.T) {
	if _, err := New(-1); err != ErrBadFee {
		t.Fatal("neg fee")
	}
	if _, err := New(BpsDenom + 1); err != ErrBadFee {
		t.Fatal("big fee")
	}
}

func TestDepositWithdraw(t *testing.T) {
	l := mk(t, 0)
	wantErr(t, l.Deposit(alice, 0), ErrBadAmount)
	wantErr(t, l.Deposit(alice, -5), ErrBadAmount)
	wantErr(t, l.Deposit(alice, 100), nil)
	wantErr(t, l.Withdraw(alice, 101), ErrInsufficient)
	wantErr(t, l.Withdraw(alice, 0), ErrBadAmount)
	wantErr(t, l.Withdraw(alice, 40), nil)
	if l.Balance(alice) != 60 || !l.CheckInvariant() {
		t.Fatal("balance/invariant")
	}
}

func TestDepositOverflow(t *testing.T) {
	l := mk(t, 0)
	wantErr(t, l.Deposit(alice, 1<<62), nil)
	wantErr(t, l.Deposit(alice, 1<<62), ErrOverflow)
}

func TestChargeSelfAgentNoAllowance(t *testing.T) {
	l := mk(t, 0)
	l.Deposit(alice, 100)
	r, err := l.Charge(alice, alice, prov, 10, "c1", 1000)
	wantErr(t, err, nil)
	if r.Amount != 10 || l.Balance(prov) != 10 || l.Balance(alice) != 90 {
		t.Fatal("bad balances")
	}
}

func TestChargeNeedsAuthorization(t *testing.T) {
	l := mk(t, 0)
	l.Deposit(alice, 100)
	_, err := l.Charge(alice, agent, prov, 10, "c1", 1000)
	wantErr(t, err, ErrNotAuthorized)
	if l.Balance(alice) != 100 {
		t.Fatal("must not mutate on failure")
	}
}

func TestGuardrails(t *testing.T) {
	l := mk(t, 0)
	l.Deposit(alice, 1000)
	wantErr(t, l.Authorize(alice, agent, 0, 10), ErrBadAmount)
	wantErr(t, l.Authorize(alice, agent, 20, 10), ErrBadAmount)
	wantErr(t, l.Authorize(alice, agent, 10, 25), nil)

	_, err := l.Charge(alice, agent, prov, 11, "a", 0)
	wantErr(t, err, ErrExceedsCall)
	_, err = l.Charge(alice, agent, prov, 10, "b", 0)
	wantErr(t, err, nil)
	_, err = l.Charge(alice, agent, prov, 10, "c", 0)
	wantErr(t, err, nil)
	// 20 spent, cap 25: another 10 -> 30 > 25
	_, err = l.Charge(alice, agent, prov, 10, "d", 0)
	wantErr(t, err, ErrExceedsDaily)
	// still ok for 5
	_, err = l.Charge(alice, agent, prov, 5, "e", 0)
	wantErr(t, err, nil)
	// next day resets
	_, err = l.Charge(alice, agent, prov, 10, "f", SecondsPerDay)
	wantErr(t, err, nil)
	al, _ := l.Allowance(alice, agent)
	if al.SpentToday != 10 || al.Day != 1 {
		t.Fatalf("day rollover: %+v", al)
	}
}

func TestRevoke(t *testing.T) {
	l := mk(t, 0)
	l.Deposit(alice, 100)
	l.Authorize(alice, agent, 10, 100)
	if !l.Revoke(alice, agent) || l.Revoke(alice, agent) {
		t.Fatal("revoke semantics")
	}
	_, err := l.Charge(alice, agent, prov, 1, "x", 0)
	wantErr(t, err, ErrNotAuthorized)
}

func TestReplay(t *testing.T) {
	l := mk(t, 0)
	l.Deposit(alice, 100)
	_, err := l.Charge(alice, alice, prov, 10, "same", 0)
	wantErr(t, err, nil)
	_, err = l.Charge(alice, alice, prov, 10, "same", 0)
	wantErr(t, err, ErrReplay)
	// other owner cannot reuse a callID either
	l.Deposit(bob, 100)
	_, err = l.Charge(bob, bob, prov, 10, "same", 0)
	wantErr(t, err, ErrReplay)
}

func TestCallIDValidation(t *testing.T) {
	l := mk(t, 0)
	l.Deposit(alice, 100)
	_, err := l.Charge(alice, alice, prov, 1, "", 0)
	wantErr(t, err, ErrBadCallID)
	long := ""
	for i := 0; i < MaxCallIDLen+1; i++ {
		long += "x"
	}
	_, err = l.Charge(alice, alice, prov, 1, long, 0)
	wantErr(t, err, ErrBadCallID)
}

func TestChargeBadInputs(t *testing.T) {
	l := mk(t, 0)
	l.Deposit(alice, 5)
	_, err := l.Charge(alice, alice, prov, 0, "a", 0)
	wantErr(t, err, ErrBadAmount)
	_, err = l.Charge(alice, alice, alice, 1, "b", 0)
	wantErr(t, err, ErrSelfCharge)
	_, err = l.Charge(alice, alice, prov, 6, "c", 0)
	wantErr(t, err, ErrInsufficient)
	if _, ok := l.Receipt("c"); ok {
		t.Fatal("failed charge must not leave receipt")
	}
}

func TestFeeAndInvariant(t *testing.T) {
	l := mk(t, 100) // 1%
	l.Deposit(alice, 10_000)
	r, err := l.Charge(alice, alice, prov, 1_000, "f1", 0)
	wantErr(t, err, nil)
	if r.Fee != 10 || l.Balance(prov) != 990 || l.FeePool() != 10 {
		t.Fatalf("fee split wrong: %+v pool=%d", r, l.FeePool())
	}
	if !l.CheckInvariant() {
		t.Fatal("invariant after charge")
	}
	l.Withdraw(prov, 990)
	if got := l.ClaimFees(); got != 10 {
		t.Fatal("claim fees", got)
	}
	if !l.CheckInvariant() {
		t.Fatal("invariant after withdrawals")
	}
	p := l.Account(prov)
	if p.Earned != 990 || p.Served != 1 {
		t.Fatalf("provider stats %+v", p)
	}
}

func TestIsPaid(t *testing.T) {
	l := mk(t, 0)
	l.Deposit(alice, 100)
	l.Charge(alice, alice, prov, 10, "p1", 0)
	if !l.IsPaid("p1", prov, 10) {
		t.Fatal("should be paid")
	}
	if l.IsPaid("p1", prov, 11) || l.IsPaid("p1", bob, 10) || l.IsPaid("nope", prov, 1) {
		t.Fatal("false positives")
	}
}
