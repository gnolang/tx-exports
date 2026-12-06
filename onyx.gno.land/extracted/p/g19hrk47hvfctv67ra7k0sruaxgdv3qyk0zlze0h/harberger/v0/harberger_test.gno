package harberger

import (
	"strings"
	"testing"
)

var (
	alice = address("g1alice0000000000000000000000000000000000")
	bob   = address("g1bob00000000000000000000000000000000000")
	carol = address("g1carol0000000000000000000000000000000000")
)

const gnot int64 = 1_000_000

// ledger tracks coins entering and leaving the market, to check that the
// realm would always hold exactly what the market owes.
type ledger struct{ in, out int64 }

func (l *ledger) pays(out []Transfer) {
	for _, t := range out {
		l.out += t.Amount
	}
}

func solvent(t *testing.T, m *Market, l *ledger) {
	t.Helper()
	if l.in-l.out != m.Owes() {
		t.Fatalf("holds %d but owes %d", l.in-l.out, m.Owes())
	}
}

func mustBuy(t *testing.T, m *Market, l *ledger, who address, i int, price, sent, h int64) []Transfer {
	t.Helper()
	out, err := m.Buy(who, i, price, sent, h)
	if err != nil {
		t.Fatalf("buy %d: %s", i, err.Error())
	}
	l.in += sent
	l.pays(out)
	return out
}

func expectErr(t *testing.T, err error, part string) {
	t.Helper()
	if err == nil || !strings.Contains(err.Error(), part) {
		t.Fatalf("want an error containing %q, got %v", part, err)
	}
}

func market() *Market { return New(DefaultConfig(), 16) }

func TestClaimEmptyLot(t *testing.T) {
	m, l := market(), &ledger{}
	out := mustBuy(t, m, l, alice, 3, 5*gnot, 2*gnot, 10)
	p := m.Lot(3)
	if len(out) != 0 || p == nil || p.Owner != alice || p.Price != 5*gnot || p.Deposit != gnot || p.PaidFor != gnot {
		t.Fatalf("unexpected lot after a claim: %+v", p)
	}
	if m.Held() != 1 || m.Stats().TotalFees != gnot {
		t.Fatalf("held %d, fees %d", m.Held(), m.Stats().TotalFees)
	}
	solvent(t, m, l)
}

func TestClaimFeeGoesToHolders(t *testing.T) {
	m, l := market(), &ledger{}
	mustBuy(t, m, l, alice, 0, 5*gnot, 2*gnot, 100) // no holders yet: the fee waits as dust
	mustBuy(t, m, l, bob, 1, 5*gnot, 2*gnot, 100)   // fee and dust go to alice's lot
	if m.Pending(alice) != 2*gnot || m.Pending(bob) != 0 {
		t.Fatalf("alice %d bob %d", m.Pending(alice), m.Pending(bob))
	}
	solvent(t, m, l)
}

func TestBuyout(t *testing.T) {
	m, l := market(), &ledger{}
	mustBuy(t, m, l, alice, 2, 5*gnot, 2*gnot, 100)
	h := 100 + DefaultConfig().PeriodBlocks/2
	out := mustBuy(t, m, l, bob, 2, 8*gnot, 6*gnot, h)
	want := 5*gnot + gnot - m.PeriodTax(5*gnot)/2
	if len(out) != 1 || out[0].To != alice || out[0].Amount != want {
		t.Fatalf("payout %+v, want %d to alice", out, want)
	}
	p := m.Lot(2)
	if p.Owner != bob || p.Price != 8*gnot || p.Deposit != gnot || p.Sales != 1 {
		t.Fatalf("unexpected lot after a buyout: %+v", p)
	}
	if m.Earned(alice) < 4*gnot {
		t.Fatalf("alice earned %d, want her 4 GNOT profit", m.Earned(alice))
	}
	solvent(t, m, l)
}

func TestTaxIsShared(t *testing.T) {
	m, l := market(), &ledger{}
	mustBuy(t, m, l, alice, 0, 10*gnot, 6*gnot, 0)
	mustBuy(t, m, l, bob, 1, 10*gnot, 6*gnot, 0)
	before := m.Pending(alice) + m.Pending(bob)
	m.Settle(DefaultConfig().PeriodBlocks)
	tax := 2 * m.PeriodTax(10*gnot)
	if m.Stats().TotalTax != tax || m.Pending(alice)+m.Pending(bob)-before != tax {
		t.Fatalf("tax %d, shared %d, want %d", m.Stats().TotalTax, m.Pending(alice)+m.Pending(bob)-before, tax)
	}
	if m.Pending(alice) != m.Pending(bob)+2*gnot {
		t.Fatalf("tax not split equally: alice %d bob %d", m.Pending(alice), m.Pending(bob))
	}
	solvent(t, m, l)
}

func TestForeclosure(t *testing.T) {
	m, l := market(), &ledger{}
	var events []Reason
	m.OnChange = func(i int, from, to address, why Reason) { events = append(events, why) }
	price := 5 * gnot
	mustBuy(t, m, l, alice, 5, price, gnot+m.MinDeposit(price), 0)
	mustBuy(t, m, l, bob, 6, price, gnot+10*m.MinDeposit(price), 0)
	m.Settle(2 * DefaultConfig().PeriodBlocks)
	if m.Lot(5) != nil || m.Lot(6) == nil || m.Held() != 1 {
		t.Fatalf("alice's lot should be foreclosed and bob's held")
	}
	if len(events) != 3 || events[2] != Foreclosed {
		t.Fatalf("events %v", events)
	}
	solvent(t, m, l)
}

func TestOwnerActions(t *testing.T) {
	m, l := market(), &ledger{}
	mustBuy(t, m, l, alice, 4, 5*gnot, 3*gnot, 0)
	if err := m.SetPrice(alice, 4, 9*gnot, 10); err != nil || m.Lot(4).Price != 9*gnot {
		t.Fatalf("set price: %v", err)
	}
	if err := m.TopUp(alice, 4, gnot, 20); err != nil {
		t.Fatalf("top up: %v", err)
	}
	l.in += gnot
	out, err := m.Withdraw(alice, 4, gnot/2, 30)
	if err != nil {
		t.Fatalf("withdraw: %v", err)
	}
	l.pays(out)
	solvent(t, m, l)
	out, err = m.Abandon(alice, 4, 40)
	if err != nil || m.Lot(4) != nil || m.Held() != 0 {
		t.Fatalf("abandon: %v", err)
	}
	l.pays(out)
	solvent(t, m, l)
}

func TestClaimDividends(t *testing.T) {
	m, l := market(), &ledger{}
	mustBuy(t, m, l, alice, 0, 5*gnot, 2*gnot, 0)
	mustBuy(t, m, l, bob, 1, 5*gnot, 2*gnot, 0)
	out, err := m.Claim(alice, 10)
	if err != nil || len(out) != 1 || out[0].To != alice || out[0].Amount < 2*gnot || m.Pending(alice) != 0 {
		t.Fatalf("claim: %v %+v", err, out)
	}
	l.pays(out)
	_, err = m.Claim(carol, 10)
	expectErr(t, err, "nothing to claim")
	solvent(t, m, l)
}

func TestErrors(t *testing.T) {
	m, l := market(), &ledger{}
	mustBuy(t, m, l, alice, 0, 5*gnot, 2*gnot, 0)
	_, err := m.Buy(alice, 0, 6*gnot, 9*gnot, 1)
	expectErr(t, err, "already hold")
	_, err = m.Buy(bob, 0, 6*gnot, 5*gnot, 1)
	expectErr(t, err, "send at least")
	_, err = m.Buy(bob, 16, 6*gnot, 9*gnot, 1)
	expectErr(t, err, "no lot 16")
	_, err = m.Buy(bob, 1, 1, 9*gnot, 1)
	expectErr(t, err, "price must be between")
	expectErr(t, m.SetPrice(bob, 0, 2*gnot, 1), "do not hold")
	expectErr(t, m.SetPrice(bob, 1, 2*gnot, 1), "no holder")
	expectErr(t, m.TopUp(alice, 0, 0, 1), "send some coins")
	_, err = m.Withdraw(alice, 0, 10*gnot, 1)
	expectErr(t, err, "below your deposit")
	solvent(t, m, l)
}

func TestConfigChecked(t *testing.T) {
	defer func() {
		if recover() == nil {
			t.Fatalf("a zero tax rate should panic")
		}
	}()
	c := DefaultConfig()
	c.TaxBps = 0
	New(c, 4)
}

func TestFormat(t *testing.T) {
	for in, want := range map[int64]string{0: "0 GNOT", gnot: "1 GNOT", 1_250_000: "1.25 GNOT", 5: "0.000005 GNOT", -gnot / 2: "-0.5 GNOT"} {
		if got := Format(in); got != want {
			t.Fatalf("Format(%d) = %q, want %q", in, got, want)
		}
	}
}

// 300 mixed actions over a long stretch of blocks; after every one, the
// coins in minus the coins out must equal what the market owes.
func TestSolvencyUnderChurn(t *testing.T) {
	m, l := market(), &ledger{}
	people := []address{alice, bob, carol}
	h := int64(0)
	for step := 0; step < 300; step++ {
		who := people[step%3]
		i := (step * 7) % m.Size()
		h += int64((step*37)%3000) + 1
		price := gnot + int64((step*13)%20)*gnot
		switch step % 6 {
		case 0, 1, 2:
			m.Settle(h)
			if p := m.Lot(i); p != nil && p.Owner == who {
				continue
			}
			sent := m.Cost(i) + m.MinDeposit(price) + int64(step%4)*gnot
			mustBuy(t, m, l, who, i, price, sent, h)
		case 3:
			if out, err := m.Claim(who, h); err == nil {
				l.pays(out)
			}
		case 4:
			if out, err := m.Abandon(who, i, h); err == nil {
				l.pays(out)
			}
		case 5:
			if out, err := m.Withdraw(who, i, gnot/10, h); err == nil {
				l.pays(out)
			}
		}
		solvent(t, m, l)
	}
	if l.out > l.in {
		t.Fatalf("paid out more than came in")
	}
}
