package odds

import "testing"

func TestYesBps(t *testing.T) {
	cases := []struct{ yes, no, want uint64 }{
		{0, 0, 5000},
		{1, 1, 5000},
		{3, 1, 7500},
		{0, 10, 0},
		{10, 0, 10000},
	}
	for _, c := range cases {
		if got := YesBps(c.yes, c.no); got != c.want {
			t.Fatalf("YesBps(%d,%d) = %d, want %d", c.yes, c.no, got, c.want)
		}
	}
}

func TestPayout(t *testing.T) {
	// Yes pool 100, No pool 300 -> total 400. A 25-stake Yes winner gets 100.
	if got := Payout(25, 100, 400); got != 100 {
		t.Fatalf("got %d, want 100", got)
	}
	// All winners together never exceed the total pool (rounding is downward).
	sum := Payout(33, 100, 400) + Payout(67, 100, 400)
	if sum > 400 {
		t.Fatalf("payouts %d exceed pool 400", sum)
	}
	// Large values must not overflow.
	if got := Payout(1<<60, 1<<60, 1<<62); got != 1<<62 {
		t.Fatalf("large payout wrong: %d", got)
	}
}

func TestPayoutRejectsBadState(t *testing.T) {
	defer func() {
		if recover() == nil {
			t.Fatal("expected panic for empty winning pool")
		}
	}()
	Payout(1, 0, 10)
}
