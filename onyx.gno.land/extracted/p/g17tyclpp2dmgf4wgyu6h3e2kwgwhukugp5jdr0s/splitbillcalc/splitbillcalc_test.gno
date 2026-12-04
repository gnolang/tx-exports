package splitbillcalc

import "testing"

// Fixed test addresses (valid bech32, no keys needed for pure math tests).
var (
	alice = address("g125em6arxsnj49vx35f0n0z34putv5ty3376fg5")
	bob   = address("g13awn2575t8s2vf3svlprc4dg0e9z5wchejdxk8")
	carol = address("g148esskg7wzxxw6axwv4j5nkgjzdp6v4zmy3pwc")
	dave  = address("g15ge0ae9077eh40erwrn2eq0xw6wupwqthpv34l")
)

func eq(t *testing.T, want, got int64, what string) {
	t.Helper()
	if want != got {
		t.Fatalf("%s: want %d, got %d", what, want, got)
	}
}

func TestNetBalancesSimple(t *testing.T) {
	// Alice fronts 90 for Alice, Bob and Carol: each share is 30.
	bal, err := NetBalances([]Expense{
		{Payer: alice, Amount: 90, Participants: []address{alice, bob, carol}},
	})
	if err != nil {
		t.Fatal(err)
	}
	eq(t, 60, bal[alice], "alice")
	eq(t, -30, bal[bob], "bob")
	eq(t, -30, bal[carol], "carol")
	eq(t, 60, TotalDebt(bal), "total debt")
}

func TestNetBalancesRemainder(t *testing.T) {
	// 100 split between 3 people does not divide evenly; balances must
	// still sum to zero and the full amount must be accounted for.
	bal, err := NetBalances([]Expense{
		{Payer: dave, Amount: 100, Participants: []address{alice, bob, carol}},
	})
	if err != nil {
		t.Fatal(err)
	}
	var sum int64
	for _, b := range bal {
		sum += b
	}
	eq(t, 0, sum, "sum of balances")
	eq(t, 100, bal[dave], "dave")
	eq(t, 100, TotalDebt(bal), "total debt")
}

func TestNetBalancesSubset(t *testing.T) {
	// Only Bob and Carol share this one; Alice is not involved.
	bal, err := NetBalances([]Expense{
		{Payer: bob, Amount: 50, Participants: []address{bob, carol}},
	})
	if err != nil {
		t.Fatal(err)
	}
	eq(t, 25, bal[bob], "bob")
	eq(t, -25, bal[carol], "carol")
	if _, ok := bal[alice]; ok {
		t.Fatal("alice should not appear in balances")
	}
}

func TestNetBalancesErrors(t *testing.T) {
	if _, err := NetBalances([]Expense{
		{Payer: alice, Amount: 0, Participants: []address{alice}},
	}); err == nil {
		t.Fatal("expected error for zero amount")
	}
	if _, err := NetBalances([]Expense{
		{Payer: alice, Amount: 10, Participants: nil},
	}); err == nil {
		t.Fatal("expected error for empty participants")
	}
}

func TestSettleTransfers(t *testing.T) {
	bal, err := NetBalances([]Expense{
		{Payer: alice, Amount: 90, Participants: []address{alice, bob, carol}},
		{Payer: bob, Amount: 60, Participants: []address{alice, bob}},
	})
	if err != nil {
		t.Fatal(err)
	}
	// alice: +90-30-30 = +30 ; bob: -30+60-30 = 0 ; carol: -30
	eq(t, 30, bal[alice], "alice")
	eq(t, 0, bal[bob], "bob")
	eq(t, -30, bal[carol], "carol")

	trs := SettleTransfers(bal)
	if len(trs) != 1 {
		t.Fatalf("want 1 transfer, got %d", len(trs))
	}
	if trs[0].From != carol || trs[0].To != alice || trs[0].Amount != 30 {
		t.Fatalf("unexpected transfer: %+v", trs[0])
	}
}

func TestSettleTransfersMinimal(t *testing.T) {
	bal := map[address]int64{alice: 100, bob: -60, carol: -40}
	trs := SettleTransfers(bal)
	if len(trs) != 2 {
		t.Fatalf("want 2 transfers, got %d", len(trs))
	}
	// Applying all transfers must zero every balance.
	for _, tr := range trs {
		bal[tr.From] += tr.Amount
		bal[tr.To] -= tr.Amount
	}
	for a, b := range bal {
		if b != 0 {
			t.Fatalf("balance of %s not settled: %d", a, b)
		}
	}
}
