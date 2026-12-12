package tabkit

import "testing"

var (
	ada = address("g1r9m6506ufc8uzqleeqfxl90x2ksrjhxh5fu8zu")
	bo  = address("g1c95ztnfg705qccua0z2l9gy3r2d5u90a5tt28m")
	cy  = address("g163y8f3th5e6mu04wcp8yfp74xpsscjm3k9nx9m")
)

func TestSplitExact(t *testing.T) {
	got := Split(9000000, 3)
	for i, v := range got {
		if v != 3000000 {
			t.Fatalf("part %d = %d, want 3000000", i, v)
		}
	}
}

func TestSplitRemainderGoesToTheFront(t *testing.T) {
	got := Split(10, 3) // 4, 3, 3
	if got[0] != 4 || got[1] != 3 || got[2] != 3 {
		t.Fatalf("got %v, want [4 3 3]", got)
	}
	var sum int64
	for _, v := range got {
		sum += v
	}
	if sum != 10 {
		t.Fatalf("parts sum to %d, want 10", sum)
	}
}

func TestSplitOneMember(t *testing.T) {
	got := Split(1234567, 1)
	if len(got) != 1 || got[0] != 1234567 {
		t.Fatalf("got %v", got)
	}
}

func TestNetSingleRound(t *testing.T) {
	rounds := []Round{{
		Payer:  ada,
		Amount: 9000,
		Shares: []Share{{ada, 3000}, {bo, 3000}, {cy, 3000}},
	}}
	nets := NetBalances([]address{ada, bo, cy}, rounds)
	if nets[0].Amount != 6000 {
		t.Fatalf("ada net = %d, want 6000", nets[0].Amount)
	}
	if nets[1].Amount != -3000 || nets[2].Amount != -3000 {
		t.Fatalf("bo/cy nets = %d/%d, want -3000", nets[1].Amount, nets[2].Amount)
	}
}

func TestNetFrozenSharesIgnoreLaterMembers(t *testing.T) {
	// A round added before cy joined must not charge cy.
	rounds := []Round{{Payer: ada, Amount: 4000, Shares: []Share{{ada, 2000}, {bo, 2000}}}}
	nets := NetBalances([]address{ada, bo, cy}, rounds)
	if nets[2].Amount != 0 {
		t.Fatalf("cy net = %d, want 0", nets[2].Amount)
	}
	if nets[0].Amount != 2000 || nets[1].Amount != -2000 {
		t.Fatalf("ada/bo = %d/%d, want 2000/-2000", nets[0].Amount, nets[1].Amount)
	}
}

func TestSettleTwoMembers(t *testing.T) {
	nets := []Net{{ada, -5000}, {bo, 5000}}
	got := Settle(nets)
	if len(got) != 1 {
		t.Fatalf("got %d transfers, want 1", len(got))
	}
	if got[0].From != ada || got[0].To != bo || got[0].Amount != 5000 {
		t.Fatalf("got %+v", got[0])
	}
}

func TestSettleClearsAThreeWayTab(t *testing.T) {
	nets := NetBalances([]address{ada, bo, cy}, []Round{
		{Payer: ada, Amount: 30000, Shares: []Share{{ada, 10000}, {bo, 10000}, {cy, 10000}}},
		{Payer: bo, Amount: 12000, Shares: []Share{{ada, 4000}, {bo, 4000}, {cy, 4000}}},
	})
	// ada paid 30000, owes 14000 -> +16000; bo paid 12000, owes 14000 -> -2000;
	// cy paid 0, owes 14000 -> -14000.
	if nets[0].Amount != 16000 || nets[1].Amount != -2000 || nets[2].Amount != -14000 {
		t.Fatalf("nets = %+v", nets)
	}
	got := Settle(nets)
	if len(got) != 2 {
		t.Fatalf("got %d transfers, want 2: %+v", len(got), got)
	}
	// Largest debtor is cy, largest creditor ada.
	if got[0].From != cy || got[0].To != ada || got[0].Amount != 14000 {
		t.Fatalf("first transfer = %+v", got[0])
	}
	if got[1].From != bo || got[1].To != ada || got[1].Amount != 2000 {
		t.Fatalf("second transfer = %+v", got[1])
	}
	// Nothing left over: applying the transfers to the original nets clears them.
	left := make([]Net, len(nets))
	copy(left, nets)
	for _, x := range got {
		for i := range left {
			if left[i].Addr == x.From {
				left[i].Amount += x.Amount
			}
			if left[i].Addr == x.To {
				left[i].Amount -= x.Amount
			}
		}
	}
	for _, n := range left {
		if n.Amount != 0 {
			t.Fatalf("leftover %s = %d", ShortAddr(n.Addr), n.Amount)
		}
	}
}

func TestSettleBalancedIsEmpty(t *testing.T) {
	got := Settle([]Net{{ada, 0}, {bo, 0}})
	if len(got) != 0 {
		t.Fatalf("got %+v, want none", got)
	}
}

func TestFormatGNOT(t *testing.T) {
	cases := []struct {
		in   int64
		want string
	}{
		{0, "0.00"},
		{1, "0.000001"},
		{500000, "0.50"},
		{1000000, "1.00"},
		{12345678, "12.345678"},
		{2000000000, "2,000.00"},
		{-2500000, "-2.50"},
	}
	for _, c := range cases {
		if got := FormatGNOT(c.in); got != c.want {
			t.Fatalf("FormatGNOT(%d) = %q, want %q", c.in, got, c.want)
		}
	}
}

func TestCommas(t *testing.T) {
	if got := Commas(1234567); got != "1,234,567" {
		t.Fatalf("got %q", got)
	}
	if got := Commas(999); got != "999" {
		t.Fatalf("got %q", got)
	}
}
