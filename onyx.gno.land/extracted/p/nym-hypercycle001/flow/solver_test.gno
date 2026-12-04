package flow

import (
	"math"
	"testing"
)

func TestFullRing100PercentZeroCashNetting(t *testing.T) {
	// 4-party perfect ring: A->B->C->D->A, each 5,000 ugnot = 20,000 gross settled with $0 cash!
	edges := []Edge{
		{ID: 1, From: "alice", To: "bob", Amount: 5000},
		{ID: 2, From: "bob", To: "carol", Amount: 5000},
		{ID: 3, From: "carol", To: "dave", Amount: 5000},
		{ID: 4, From: "dave", To: "alice", Amount: 5000},
	}
	before := NetPositions(edges)
	res := CancelCycles(edges)
	after := NetPositions(res.ResidualEdges)

	if res.TotalCleared != 20_000 || res.ResidualAfter != 0 || res.CompressionBps != 10_000 {
		t.Fatalf("expected 100%% compression (20000 cleared, 0 residual), got %+v", res)
	}
	assertNetPositionInvariant(t, before, after)
}

func TestIntersectingCyclesPreserveAllNetPositions(t *testing.T) {
	// Two overlapping cycles + a residual DAG tail:
	// Ring 1: A->B (1000), B->C (700), C->A (800) -> bottleneck 700 -> clears 2100!
	// Ring 2: A->B (300 left), B->D (500), D->A (400) -> bottleneck 300 -> clears 900!
	// Total cleared = 3000 with $0 liquidity!
	edges := []Edge{
		{ID: 1, From: "A", To: "B", Amount: 1000},
		{ID: 2, From: "B", To: "C", Amount: 700},
		{ID: 3, From: "C", To: "A", Amount: 800},
		{ID: 4, From: "B", To: "D", Amount: 500},
		{ID: 5, From: "D", To: "A", Amount: 400},
		{ID: 6, From: "D", To: "E", Amount: 250}, // pure DAG tail
	}
	before := NetPositions(edges)
	res := CancelCycles(edges)
	after := NetPositions(res.ResidualEdges)

	if res.TotalCleared != 3000 {
		t.Fatalf("expected 3000 cleared across 2 intersecting rings, got %d (cycles=%d)", res.TotalCleared, len(res.Cycles))
	}
	if res.GrossBefore != res.TotalCleared+res.ResidualAfter {
		t.Fatalf("volume conservation failed: %d != %d + %d", res.GrossBefore, res.TotalCleared, res.ResidualAfter)
	}
	// Residual graph MUST have zero remaining cycles.
	res2 := CancelCycles(res.ResidualEdges)
	if res2.TotalCleared != 0 {
		t.Fatalf("residual graph still contained a cycle!")
	}
	assertNetPositionInvariant(t, before, after)
}

func TestPureDAGClearsZero(t *testing.T) {
	edges := []Edge{
		{ID: 1, From: "A", To: "B", Amount: 500},
		{ID: 2, From: "B", To: "C", Amount: 500},
	}
	res := CancelCycles(edges)
	if res.TotalCleared != 0 || res.ResidualAfter != 1000 {
		t.Fatalf("expected 0 cleared on DAG, got %+v", res)
	}
}

func TestAdversarialMaxInt64OverflowAndDivideByZero(t *testing.T) {
	// HIGH-2 regression #1: 10^15 cycle (3*10^15 cleared > maxInt64/10000) + MaxInt64 DAG edges
	// crafted so naive int64 addition wraps gross around to +1 (causing gross/10000 == 0 divide-by-zero panic).
	const cycWeight int64 = 1_000_000_000_000_000
	wrapEdges := []Edge{
		{ID: 1, From: "A", To: "B", Amount: cycWeight},
		{ID: 2, From: "B", To: "C", Amount: cycWeight},
		{ID: 3, From: "C", To: "A", Amount: cycWeight},
		{ID: 4, From: "D", To: "E", Amount: math.MaxInt64},
		{ID: 5, From: "E", To: "F", Amount: math.MaxInt64 - 3*cycWeight + 3},
	}
	beforeWrap := NetPositions(wrapEdges)
	resWrap := CancelCycles(wrapEdges)
	afterWrap := NetPositions(resWrap.ResidualEdges)

	if resWrap.GrossBefore != math.MaxInt64 {
		t.Fatalf("expected GrossBefore saturated at MaxInt64, got %d", resWrap.GrossBefore)
	}
	if resWrap.TotalCleared != 3*cycWeight {
		t.Fatalf("expected TotalCleared=%d, got %d", 3*cycWeight, resWrap.TotalCleared)
	}
	if resWrap.ResidualAfter != math.MaxInt64 {
		t.Fatalf("expected ResidualAfter saturated at MaxInt64, got %d", resWrap.ResidualAfter)
	}
	if resWrap.CompressionBps < 0 || resWrap.CompressionBps > 10_000 || resWrap.CompressionBps != 3 {
		t.Fatalf("expected CompressionBps=3 in [0, 10000], got %d", resWrap.CompressionBps)
	}
	assertNetPositionInvariant(t, beforeWrap, afterWrap)

	// HIGH-2 regression #2: 10^15 cycle + two full MaxInt64 DAG edges.
	dagMaxEdges := []Edge{
		{ID: 10, From: "A", To: "B", Amount: cycWeight},
		{ID: 11, From: "B", To: "C", Amount: cycWeight},
		{ID: 12, From: "C", To: "A", Amount: cycWeight},
		{ID: 13, From: "X", To: "Y", Amount: math.MaxInt64},
		{ID: 14, From: "Y", To: "Z", Amount: math.MaxInt64},
	}
	beforeDag := NetPositions(dagMaxEdges)
	resDag := CancelCycles(dagMaxEdges)
	afterDag := NetPositions(resDag.ResidualEdges)

	if resDag.GrossBefore != math.MaxInt64 || resDag.TotalCleared != 3*cycWeight {
		t.Fatalf("unexpected result on MaxInt64 DAG edges: %+v", resDag)
	}
	if resDag.CompressionBps < 0 || resDag.CompressionBps > 10_000 {
		t.Fatalf("CompressionBps out of [0, 10000]: %d", resDag.CompressionBps)
	}
	assertNetPositionInvariant(t, beforeDag, afterDag)

	// HIGH-2 regression #3: Full MaxInt64 4-party cycle testing satMul64(MaxInt64, 4) and 100% clamp.
	maxRing := []Edge{
		{ID: 20, From: "N1", To: "N2", Amount: math.MaxInt64},
		{ID: 21, From: "N2", To: "N3", Amount: math.MaxInt64},
		{ID: 22, From: "N3", To: "N4", Amount: math.MaxInt64},
		{ID: 23, From: "N4", To: "N1", Amount: math.MaxInt64},
	}
	beforeMax := NetPositions(maxRing)
	resMax := CancelCycles(maxRing)
	afterMax := NetPositions(resMax.ResidualEdges)

	if resMax.GrossBefore != math.MaxInt64 || resMax.TotalCleared != math.MaxInt64 || resMax.ResidualAfter != 0 || resMax.CompressionBps != 10_000 {
		t.Fatalf("expected clean saturation & 10000 bps on MaxInt64 ring, got %+v", resMax)
	}
	assertNetPositionInvariant(t, beforeMax, afterMax)
}

func TestMulDiv128AndSaturatingHelpers(t *testing.T) {
	if got := mulDiv128(12345, 10_000, 0); got != 0 {
		t.Fatalf("expected 0 on zero divisor, got %d", got)
	}
	if got := mulDiv128(^uint64(0), ^uint64(0), 1); got != ^uint64(0) {
		t.Fatalf("expected MaxUint64 on quotient overflow, got %d", got)
	}
	if got := satAdd64(math.MaxInt64, 1); got != math.MaxInt64 {
		t.Fatalf("expected MaxInt64 saturation, got %d", got)
	}
	if got := satAdd64(math.MinInt64, -1); got != math.MinInt64 {
		t.Fatalf("expected MinInt64 saturation, got %d", got)
	}
	if got := satMul64(math.MaxInt64, 3); got != math.MaxInt64 {
		t.Fatalf("expected MaxInt64 mul saturation, got %d", got)
	}
	if got := satMul64(math.MinInt64, 2); got != math.MinInt64 {
		t.Fatalf("expected MinInt64 mul saturation, got %d", got)
	}
	if got := satMul64(math.MinInt64, -1); got != math.MaxInt64 {
		t.Fatalf("expected MaxInt64 on MinInt64*-1, got %d", got)
	}
}

func assertNetPositionInvariant(t *testing.T, before, after map[string]int64) {
	t.Helper()
	for k, v := range before {
		if after[k] != v {
			t.Fatalf("net position violated for %s: before=%d after=%d", k, v, after[k])
		}
	}
	for k, v := range after {
		if before[k] != v {
			t.Fatalf("net position violated for %s: before=%d after=%d", k, before[k], v)
		}
	}
}
