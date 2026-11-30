package vita

import "testing"

// Pure maths: notional, fee direction, and the display formatters. The full
// caller-gated buy/sell flow is verified on-chain (the gno test harness leaves
// init's caller empty, so admin/updater can't be driven here).

func TestNotional(t *testing.T) {
	// 1.0 share at $190.42 -> $190.42 of notional (micro-USD).
	if got := notionalMicroUSD(190420000, 1000000); got != 190420000 {
		t.Fatalf("notional 1 share: got %d want 190420000", got)
	}
	// 0.5 share -> half.
	if got := notionalMicroUSD(190420000, 500000); got != 95210000 {
		t.Fatalf("notional 0.5 share: got %d want 95210000", got)
	}
}

func TestFeeDirection(t *testing.T) {
	notional := int64(190420000)
	buy := notional * (bpsDenom + feeBps) / bpsDenom
	sell := notional * (bpsDenom - feeBps) / bpsDenom
	if buy != 190991260 {
		t.Fatalf("buy cost: got %d want 190991260", buy)
	}
	if sell != 189848740 {
		t.Fatalf("sell proceeds: got %d want 189848740", sell)
	}
	if !(buy > notional && sell < notional) {
		t.Fatalf("fee direction wrong: buy=%d sell=%d notional=%d", buy, sell, notional)
	}
}

func TestUsdFmt(t *testing.T) {
	cases := []struct {
		in   int64
		want string
	}{
		{190420000, "$190.42"},
		{190991260, "$190.99"},
		{1000000, "$1.00"},
		{1050000, "$1.05"},
		{0, "$0.00"},
	}
	for _, c := range cases {
		if got := usdFmt(c.in); got != c.want {
			t.Fatalf("usdFmt(%d): got %s want %s", c.in, got, c.want)
		}
	}
}

func TestSharesFmt(t *testing.T) {
	cases := []struct {
		in   int64
		want string
	}{
		{1000000, "1.000000"},
		{1500000, "1.500000"},
		{10, "0.000010"},
		{0, "0.000000"},
	}
	for _, c := range cases {
		if got := sharesFmt(c.in); got != c.want {
			t.Fatalf("sharesFmt(%d): got %s want %s", c.in, got, c.want)
		}
	}
}
