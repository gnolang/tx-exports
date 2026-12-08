package pmamm

import (
	"math"
	"testing"
)

func TestCurveReference(t *testing.T) {
	vectors := []struct{ z, cdf, density float64 }{
		{-3, 0.0013498980316301035, 0.0044318484119380075},
		{-1, 0.15865525393145707, 0.24197072451914337},
		{0, 0.5, 0.3989422804014327},
		{1, 0.8413447460685429, 0.24197072451914337},
		{3, 0.9986501019683699, 0.0044318484119380075},
	}
	for _, vector := range vectors {
		if math.Abs(Phi(vector.z)-vector.cdf) > 1e-12 || math.Abs(Pdf(vector.z)-vector.density) > 1e-12 {
			t.Fatalf("reference mismatch at %v", vector.z)
		}
		liquidity := 1e6
		x, y := ReqX(vector.z, liquidity), ReqY(vector.z, liquidity)
		if math.Abs(Invariant(x, y, liquidity)) > 1e-8 {
			t.Fatalf("reserves are off the curve at %v", vector.z)
		}
	}
}

func TestBudgetTrade(t *testing.T) {
	pool, _, _ := NewPool(1_000_000, 6300)
	if bps := PriceYesBps(pool.X, pool.Y, pool.L); bps != 6300 {
		t.Fatalf("starting price %d", bps)
	}
	fill, cost, bought := BuyWithBudget(pool, SideYes, 100_000)
	if fill <= 100_000 || cost > 100_000 || PriceYesBps(bought.X, bought.Y, bought.L) <= 6300 {
		t.Fatalf("invalid trade %d shares, cost %d", fill, cost)
	}
	out, sold := QuoteSell(bought, SideYes, fill)
	if out > cost || sold.X < 0 || sold.Y < 0 {
		t.Fatalf("round trip returned %d on cost %d", out, cost)
	}
}

func TestRoundTripAndRescale(t *testing.T) {
	pool, _, _ := NewPool(5_000_000, 5000)
	for step := int64(1); step <= 64; step++ {
		side := int(step % 2)
		amount := step*181 + 3
		cost, bought := QuoteBuy(pool, side, amount)
		out, sold := QuoteSell(bought, side, amount)
		if out > cost || Invariant(float64(sold.X), float64(sold.Y), sold.L) > 1e-6 {
			t.Fatalf("round-trip error at %d", step)
		}
		pool = bought
	}
	next, yes, no := Rescale(pool, LiquidityAt(pool.L, 0, 30, 60))
	priceChange := PriceYesBps(pool.X, pool.Y, pool.L) - PriceYesBps(next.X, next.Y, next.L)
	if priceChange < -1 || priceChange > 1 || yes <= 0 || no <= 0 {
		t.Fatalf("unexpected rescale, price change %d, released %d/%d", priceChange, yes, no)
	}
}

func TestWhaleAndDust(t *testing.T) {
	pool, _, _ := NewPool(1_000_000, 5000)
	for _, budget := range []int64{1, 100_000_000, MaxAmount / 2} {
		fill, cost, next := BuyWithBudget(pool, SideNo, budget)
		if cost > budget || cost < 1 || fill < 1 || Invariant(float64(next.X), float64(next.Y), next.L) > 1e-6 {
			t.Fatalf("invalid quote for budget %d", budget)
		}
	}
}
