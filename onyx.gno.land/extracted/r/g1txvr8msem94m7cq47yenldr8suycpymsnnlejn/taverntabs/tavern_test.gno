package taverntabs

import "testing"

func TestSplitEven(t *testing.T) {
	cases := []struct {
		amount int64
		n      int
		want   []int64
	}{
		{1000, 4, []int64{250, 250, 250, 250}},
		{1000, 3, []int64{334, 333, 333}},
		{1, 3, []int64{1, 0, 0}},
		{0, 2, []int64{0, 0}},
		{999, 7, []int64{143, 143, 143, 143, 143, 142, 142}},
	}
	for _, c := range cases {
		got := SplitEven(c.amount, c.n)
		if len(got) != len(c.want) {
			t.Fatalf("SplitEven(%d,%d) length %d, want %d", c.amount, c.n, len(got), len(c.want))
		}
		var sum int64
		for i := range got {
			if got[i] != c.want[i] {
				t.Fatalf("SplitEven(%d,%d) = %v, want %v", c.amount, c.n, got, c.want)
			}
			sum += got[i]
		}
		if sum != c.amount {
			t.Fatalf("SplitEven(%d,%d) sums to %d", c.amount, c.n, sum)
		}
	}
}

func TestNetBalancesSumsToZero(t *testing.T) {
	expenses := []Expense{
		{Payer: "alice", Amount: 1000, For: []string{"alice", "bob", "carol"}},
		{Payer: "bob", Amount: 600, For: []string{"alice", "bob"}},
		{Payer: "carol", Amount: 90, For: []string{"carol"}},
	}
	balances := NetBalances(expenses)
	var sum int64
	for _, b := range balances {
		sum += b.Amount
	}
	if sum != 0 {
		t.Fatalf("balances sum to %d, want 0", sum)
	}
	if len(balances) != 3 {
		t.Fatalf("got %d balances, want 3", len(balances))
	}
}

func TestSettleClearsEverything(t *testing.T) {
	balances := []Balance{
		{Member: "alice", Amount: 500},
		{Member: "bob", Amount: -200},
		{Member: "carol", Amount: -300},
	}
	transfers := Settle(balances)
	if len(transfers) != 2 {
		t.Fatalf("got %d transfers, want 2", len(transfers))
	}
	settled := map[string]int64{}
	for _, tr := range transfers {
		settled[tr.From] += tr.Amount
		settled[tr.To] -= tr.Amount
	}
	for _, b := range balances {
		if settled[b.Member]+b.Amount != 0 {
			t.Fatalf("%s left at %d after settling, want 0", b.Member, settled[b.Member]+b.Amount)
		}
	}
}

func TestSettleSquareTab(t *testing.T) {
	if got := Settle([]Balance{{Member: "a", Amount: 0}}); len(got) != 0 {
		t.Fatalf("square tab produced %d transfers", len(got))
	}
}

func TestMoney(t *testing.T) {
	cases := map[int64]string{0: "0.00", 5: "0.05", 50: "0.50", 1250: "12.50", 100000: "1000.00", -1250: "-12.50"}
	for in, want := range cases {
		if got := money(in); got != want {
			t.Fatalf("money(%d) = %q, want %q", in, got, want)
		}
	}
}
