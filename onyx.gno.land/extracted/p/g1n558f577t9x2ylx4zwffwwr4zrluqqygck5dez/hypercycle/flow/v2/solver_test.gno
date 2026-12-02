package flow

import "testing"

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
