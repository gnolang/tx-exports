package vita

import "testing"

// Pure perp maths: PnL sign and size, and the liquidation price in both
// directions. The caller-gated open/close/liquidate flow is verified on-chain.

func TestPerpPnL(t *testing.T) {
	// 1 share long from $190.42, mark $200.00 -> +$9.58.
	long := &perp{isLong: true, size: 1000000, entry: 190420000, margin: 19042000}
	if got := perpPnL(long, 200000000); got != 9580000 {
		t.Fatalf("long pnl: got %d want 9580000", got)
	}
	// same size short -> mirror image.
	short := &perp{isLong: false, size: 1000000, entry: 190420000, margin: 19042000}
	if got := perpPnL(short, 200000000); got != -9580000 {
		t.Fatalf("short pnl: got %d want -9580000", got)
	}
}

func TestPerpLiquidation(t *testing.T) {
	// 10x long ($19.042 margin on $190.42 notional): 10% maintenance means the
	// position liquidates once 90% of the margin is lost.
	long := &perp{isLong: true, size: 1000000, entry: 190420000, margin: 19042000}
	lp := liqPrice(long)
	if lp != 173282200 {
		t.Fatalf("long liq price: got %d want 173282200", lp)
	}
	if !liquidatable(long, lp) {
		t.Fatalf("long should be liquidatable at its liq price")
	}
	if liquidatable(long, lp+1000000) {
		t.Fatalf("long should not be liquidatable above its liq price")
	}
	// a short liquidates on the way up, symmetrically.
	short := &perp{isLong: false, size: 1000000, entry: 190420000, margin: 19042000}
	if got := liqPrice(short); got != 207557800 {
		t.Fatalf("short liq price: got %d want 207557800", got)
	}
	if !liquidatable(short, 207557800) {
		t.Fatalf("short should be liquidatable at its liq price")
	}
}
