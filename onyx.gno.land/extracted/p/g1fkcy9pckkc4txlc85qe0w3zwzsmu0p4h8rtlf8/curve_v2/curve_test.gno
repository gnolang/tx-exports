package curve_v2

import "testing"

func TestFirstBuysMatchReference(t *testing.T) {
	// Reference values computed with big integers.
	cases := []struct{ in, tokens, vx, vy uint64 }{
		{1_000_000, 95_462_633_451_957, 977_537_366_548_043, 11_240_000},
		{10_000_000, 530_138_339_920_948, 542_861_660_079_052, 20_240_000},
		{100_000, 10_377_176_015_473, 1_062_622_823_984_527, 10_340_000},
	}
	for _, c := range cases {
		cv := newDefault(t)
		tok, used := cv.QuoteBuy(c.in)
		if tok != c.tokens || used != c.in {
			t.Fatalf("quote %d: got (%d,%d) want (%d,%d)", c.in, tok, used, c.tokens, c.in)
		}
		if cv.Sold() != 0 {
			t.Fatalf("a quote must not change state")
		}
		tok, used = cv.Buy(c.in)
		if tok != c.tokens || used != c.in || cv.VirtualTokens() != c.vx || cv.VirtualQuote() != c.vy {
			t.Fatalf("buy %d: tokens %d used %d vx %d vy %d", c.in, tok, used, cv.VirtualTokens(), cv.VirtualQuote())
		}
	}
}

func TestEarlyCapCost(t *testing.T) {
	// 2% of the curve tokens costs 155,005 ugnot at the start, which the
	// realm's early-buy cap relies on.
	c := newDefault(t)
	want := c.Params().CurveTokens / 50
	nx := c.VirtualTokens() - want
	hi, lo := mul(c.VirtualTokens(), c.VirtualQuote())
	ny, _ := ceilDiv128(hi, lo, nx)
	if ny-c.VirtualQuote() != 155_005 {
		t.Fatalf("cost %d", ny-c.VirtualQuote())
	}
}

func TestBuyThenSellNeverProfits(t *testing.T) {
	for _, in := range []uint64{1, 2, 3, 7, 99, 1_000, 12_345, 1_000_000, 7_777_777, 25_000_000} {
		c := newDefault(t)
		tok, used := c.Buy(in)
		if tok == 0 {
			continue
		}
		out, err := c.Sell(tok)
		if err != nil {
			t.Fatalf("sell: %v", err)
		}
		if out > used {
			t.Fatalf("buy %d sold back for %d", used, out)
		}
		if c.Sold() != 0 {
			t.Fatalf("sold should return to 0, got %d", c.Sold())
		}
	}
}

func TestDustBuyDoesNothing(t *testing.T) {
	c := newDefault(t)
	// 1 ugnot buys ~1e8 units here, so force a zero result late in the curve.
	c.Buy(29_000_000)
	vx, vy := c.VirtualTokens(), c.VirtualQuote()
	if tok, used := c.Buy(0); tok != 0 || used != 0 {
		t.Fatalf("zero buy")
	}
	if c.VirtualTokens() != vx || c.VirtualQuote() != vy {
		t.Fatalf("state changed by a zero buy")
	}
}

func TestSellErrors(t *testing.T) {
	c := newDefault(t)
	if _, err := c.Sell(0); err != ErrZeroAmount {
		t.Fatalf("zero: %v", err)
	}
	if _, err := c.Sell(1); err != ErrExceedsSold {
		t.Fatalf("nothing sold yet: %v", err)
	}
	tok, _ := c.Buy(1_000_000)
	if _, err := c.Sell(tok + 1); err != ErrExceedsSold {
		t.Fatalf("more than sold: %v", err)
	}
	if _, err := c.QuoteSell(tok + 1); err != ErrExceedsSold {
		t.Fatalf("quote more than sold: %v", err)
	}
	if _, err := c.Sell(tok); err != nil {
		t.Fatalf("sell all: %v", err)
	}
}

func TestPartialFillAtTheEnd(t *testing.T) {
	c := newDefault(t)
	c.Buy(20_000_000)
	remaining := c.Remaining()
	tok, used := c.QuoteBuy(1_000_000_000)
	if tok != remaining {
		t.Fatalf("should fill exactly what is left: %d vs %d", tok, remaining)
	}
	if used >= 1_000_000_000 {
		t.Fatalf("should not use the whole payment: %d", used)
	}
	tok, used = c.Buy(1_000_000_000)
	if !c.Complete() || c.Sold() != c.Params().CurveTokens {
		t.Fatalf("not complete: sold %d", c.Sold())
	}
	if c.RealQuote() != c.Params().TargetRaise() {
		t.Fatalf("raise %d target %d", c.RealQuote(), c.Params().TargetRaise())
	}
	if c.ProgressBps() != 10_000 {
		t.Fatalf("progress %d", c.ProgressBps())
	}
	// A completed curve neither buys nor sells.
	if tok, used = c.Buy(1_000_000); tok != 0 || used != 0 {
		t.Fatalf("buy after completion")
	}
	if _, err := c.Sell(1); err != ErrCurveComplete {
		t.Fatalf("sell after completion: %v", err)
	}
}

func TestExactCompletionCostIsTheTarget(t *testing.T) {
	c := newDefault(t)
	_, used := c.Buy(100_000_000_000)
	if used != c.Params().TargetRaise() {
		t.Fatalf("used %d target %d", used, c.Params().TargetRaise())
	}
}

func TestProgressMonotonicAndBounded(t *testing.T) {
	c := newDefault(t)
	var last uint64
	for i := 0; i < 40 && !c.Complete(); i++ {
		c.Buy(900_000)
		p := c.ProgressBps()
		if p < last || p > 10_000 {
			t.Fatalf("progress %d after %d", p, last)
		}
		last = p
	}
}

// TestRandomWalk throws random buys and sells at the curve and checks the
// invariants after every step.
func TestRandomWalk(t *testing.T) {
	for seed := uint64(1); seed <= 30; seed++ {
		g := &lcg{s: seed * 7919}
		c := newDefault(t)
		p := c.Params()
		k0h, k0l := mul(p.VX0, p.VY0)
		var held uint64      // tokens the walker holds
		var paid, got uint64 // total quote in and out

		for step := 0; step < 400 && !c.Complete(); step++ {
			prevKh, prevKl := mul(c.VirtualTokens(), c.VirtualQuote())
			if held == 0 || g.next()%100 < 60 {
				in := g.between(1, 2_000_000)
				tok, used := c.Buy(in)
				if used > in {
					t.Fatalf("used %d > in %d", used, in)
				}
				held += tok
				paid += used
			} else {
				amt := g.between(1, held)
				out, err := c.Sell(amt)
				if err != nil {
					t.Fatalf("seed %d step %d sell: %v", seed, step, err)
				}
				held -= amt
				got += out
			}
			kh, kl := mul(c.VirtualTokens(), c.VirtualQuote())
			if !ge128(kh, kl, prevKh, prevKl) || !ge128(kh, kl, k0h, k0l) {
				t.Fatalf("seed %d step %d: k decreased", seed, step)
			}
			if c.Sold() != held {
				t.Fatalf("seed %d step %d: sold %d held %d", seed, step, c.Sold(), held)
			}
			if c.Sold() > p.CurveTokens {
				t.Fatalf("sold past the end")
			}
			// Real quote is exactly what traders paid in minus what they took out.
			if c.RealQuote() != paid-got {
				t.Fatalf("seed %d step %d: real %d paid-got %d", seed, step, c.RealQuote(), paid-got)
			}
		}
		// Unwind: selling everything back can never return more than was paid.
		if !c.Complete() && held > 0 {
			out, err := c.Sell(held)
			if err != nil {
				t.Fatalf("unwind: %v", err)
			}
			got += out
			if got > paid {
				t.Fatalf("seed %d: took out %d but only %d went in", seed, got, paid)
			}
			if c.RealQuote() != paid-got {
				t.Fatalf("seed %d: unwind accounting", seed)
			}
		}
	}
}

func TestNewCurveRejectsBadParams(t *testing.T) {
	p := DefaultParams()
	p.CurveTokens = 0
	if _, err := NewCurve(p); err == nil {
		t.Fatalf("expected error")
	}
}
