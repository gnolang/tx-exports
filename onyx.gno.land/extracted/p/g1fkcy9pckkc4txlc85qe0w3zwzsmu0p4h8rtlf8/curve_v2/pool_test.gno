package curve_v2

import "testing"

func newTestPool(t *testing.T) *Pool {
	t.Helper()
	p, err := NewPool(30_007_327, 200_000_000_000_000, 30)
	if err != nil {
		t.Fatal(err)
	}
	return p
}

func TestNewPoolValidation(t *testing.T) {
	if _, err := NewPool(0, 1, 30); err != ErrBadPool {
		t.Fatalf("zero quote")
	}
	if _, err := NewPool(1, 0, 30); err != ErrBadPool {
		t.Fatalf("zero token")
	}
	if _, err := NewPool(1, 1, MaxFeeBps+1); err != ErrBadPool {
		t.Fatalf("fee too high")
	}
}

func TestPoolBuySell(t *testing.T) {
	p := newTestPool(t)
	k0h, k0l := p.K()
	out, err := p.QuoteBuy(1_000_000)
	if err != nil || out == 0 {
		t.Fatalf("quote buy: %d %v", out, err)
	}
	if p.Quote() != 30_007_327 {
		t.Fatalf("a quote must not change state")
	}
	got, err := p.Buy(1_000_000)
	if err != nil || got != out {
		t.Fatalf("buy: %d %v", got, err)
	}
	if p.Quote() != 31_007_327 {
		t.Fatalf("the fee stays in the pool, so the full input is added: %d", p.Quote())
	}
	kh, kl := p.K()
	if !ge128(kh, kl, k0h, k0l) {
		t.Fatalf("k decreased")
	}
	back, err := p.Sell(got)
	if err != nil {
		t.Fatal(err)
	}
	if back >= 1_000_000 {
		t.Fatalf("round trip must lose to fees, got back %d", back)
	}
}

func TestPoolErrors(t *testing.T) {
	p := newTestPool(t)
	if _, err := p.Buy(0); err != ErrZeroAmount {
		t.Fatalf("zero buy")
	}
	if _, err := p.Sell(0); err != ErrZeroAmount {
		t.Fatalf("zero sell")
	}
	big := &Pool{q: maxUint64 - 5, t: 10, feeBps: 30}
	if _, err := big.Buy(10); err != ErrOverflow {
		t.Fatalf("quote overflow: %v", err)
	}
	big = &Pool{q: 10, t: maxUint64 - 5, feeBps: 30}
	if _, err := big.Sell(10); err != ErrOverflow {
		t.Fatalf("token overflow: %v", err)
	}
}

func TestPoolRandomWalkKeepsInvariants(t *testing.T) {
	for seed := uint64(1); seed <= 30; seed++ {
		g := &lcg{s: seed * 104729}
		p := newTestPool(t)
		kh, kl := p.K()
		for step := 0; step < 400; step++ {
			if g.next()%2 == 0 {
				p.Buy(g.between(1, 5_000_000))
			} else {
				p.Sell(g.between(1, 5_000_000_000_000))
			}
			nh, nl := p.K()
			if !ge128(nh, nl, kh, kl) {
				t.Fatalf("seed %d step %d: k decreased", seed, step)
			}
			kh, kl = nh, nl
			if p.Quote() == 0 || p.Token() == 0 {
				t.Fatalf("seed %d step %d: pool drained", seed, step)
			}
		}
	}
}

func TestPoolCannotBeDrained(t *testing.T) {
	p := newTestPool(t)
	// Sell an absurd amount of tokens, the pool must still hold quote.
	out, err := p.Sell(1 << 62)
	if err != nil {
		t.Fatal(err)
	}
	if out >= 30_007_327 || p.Quote() == 0 {
		t.Fatalf("drained: out %d left %d", out, p.Quote())
	}
}
