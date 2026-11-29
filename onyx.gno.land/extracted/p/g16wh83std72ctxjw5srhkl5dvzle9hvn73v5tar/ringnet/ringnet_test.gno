package ringnet

import "testing"

func TestThreeNodeCycleExactZeroCash(t *testing.T) {
	edges := []Edge{
		{ID: 1, From: "Alice", To: "Bob", Amount: 1_000_000, Memo: "design", Status: StatusActive},
		{ID: 2, From: "Bob", To: "Carol", Amount: 1_000_000, Memo: "audit", Status: StatusActive},
		{ID: 3, From: "Carol", To: "Alice", Amount: 1_000_000, Memo: "hosting", Status: StatusActive},
	}

	before := NetPositions(edges)
	updated, res := ClearAllCycles(edges, DefaultMaxRounds, DefaultMaxDepth)

	if !res.Conserved || res.MaxNetDrift != 0 {
		t.Fatalf("expected exact conservation, conserved=%v drift=%d", res.Conserved, res.MaxNetDrift)
	}
	if len(res.Cycles) != 1 {
		t.Fatalf("expected 1 cycle, got %d", len(res.Cycles))
	}
	if res.Cycles[0].Bottleneck != 1_000_000 || res.TotalGrossCleared != 3_000_000 {
		t.Fatalf("unexpected cycle clearing totals: %+v", res)
	}
	if res.EdgesFullyCleared != 3 || res.EdgesPartiallyReduced != 0 {
		t.Fatalf("expected 3 fully cleared and 0 partial, got %d / %d", res.EdgesFullyCleared, res.EdgesPartiallyReduced)
	}
	for _, e := range updated {
		if e.Amount != 0 || e.Status != StatusCleared {
			t.Fatalf("expected cleared edge with 0 remaining, got %+v", e)
		}
	}
	after := NetPositions(updated)
	if !VerifyConservation(before, after) {
		t.Fatalf("net positions drifted: before=%v after=%v", before, after)
	}
	// Verify input slice was NOT mutated.
	if edges[0].Amount != 1_000_000 {
		t.Fatal("ClearAllCycles mutated caller input slice")
	}
}

func TestFourNodeCyclePartialBottleneck(t *testing.T) {
	// Classic flagship example: 15.5 GNOT gross -> 12.0 GNOT cleared with 0 cash -> 3.5 GNOT residual!
	edges := []Edge{
		{ID: 1, From: "A", To: "B", Amount: 4_000_000, Status: StatusActive},
		{ID: 2, From: "B", To: "C", Amount: 3_000_000, Status: StatusActive},
		{ID: 3, From: "C", To: "D", Amount: 3_500_000, Status: StatusActive},
		{ID: 4, From: "D", To: "A", Amount: 5_000_000, Status: StatusActive},
	}

	before := NetPositions(edges)
	if before["A"] != 1_000_000 || before["B"] != 1_000_000 || before["C"] != -500_000 || before["D"] != -1_500_000 {
		t.Fatalf("unexpected initial net positions: %v", before)
	}

	updated, res := ClearAllCycles(edges, DefaultMaxRounds, DefaultMaxDepth)
	if len(res.Cycles) != 1 {
		t.Fatalf("expected 1 cycle, got %d", len(res.Cycles))
	}
	if res.Cycles[0].Bottleneck != 3_000_000 || res.TotalGrossCleared != 12_000_000 {
		t.Fatalf("expected bottleneck=3000000 gross=12000000, got %+v", res.Cycles[0])
	}
	if res.EdgesFullyCleared != 1 || res.EdgesPartiallyReduced != 3 {
		t.Fatalf("expected 1 full + 3 partial, got %d / %d", res.EdgesFullyCleared, res.EdgesPartiallyReduced)
	}

	// Verify exact residual edge amounts: A->B=1.0, B->C=0(cleared), C->D=0.5, D->A=2.0
	expectedAmt := []int64{1_000_000, 0, 500_000, 2_000_000}
	for i, want := range expectedAmt {
		if updated[i].Amount != want {
			t.Fatalf("edge %d expected remaining %d, got %d", updated[i].ID, want, updated[i].Amount)
		}
	}
	if updated[1].Status != StatusCleared || updated[0].Status != StatusActive {
		t.Fatalf("unexpected edge statuses: %+v", updated)
	}

	after := NetPositions(updated)
	if !VerifyConservation(before, after) || MaxNetDrift(before, after) != 0 {
		t.Fatalf("conservation violated: before=%v after=%v", before, after)
	}
	// Verify no cycles remain.
	eIDs, _, bn := FindNextCycle(updated, DefaultMaxDepth)
	if len(eIDs) != 0 || bn != 0 {
		t.Fatalf("expected no remaining cycles, found %v (bn=%d)", eIDs, bn)
	}
}

func TestFigureEightOverlappingCycles(t *testing.T) {
	// Two 3-cycles sharing vertex C:
	// Loop 1: A -> B -> C -> A (min 200)
	// Loop 2: C -> D -> E -> C (min 350)
	// Plus cross-link B -> D -> A forming additional residual cycles.
	edges := []Edge{
		{ID: 1, From: "A", To: "B", Amount: 500, Status: StatusActive},
		{ID: 2, From: "B", To: "C", Amount: 200, Status: StatusActive},
		{ID: 3, From: "C", To: "A", Amount: 400, Status: StatusActive},
		{ID: 4, From: "C", To: "D", Amount: 600, Status: StatusActive},
		{ID: 5, From: "D", To: "E", Amount: 350, Status: StatusActive},
		{ID: 6, From: "E", To: "C", Amount: 500, Status: StatusActive},
	}

	before := NetPositions(edges)
	updated, res := ClearAllCycles(edges, DefaultMaxRounds, DefaultMaxDepth)

	if len(res.Cycles) != 2 {
		t.Fatalf("expected 2 cycles cleared in figure-8, got %d", len(res.Cycles))
	}
	// 200*3 + 350*3 = 600 + 1050 = 1650
	if res.TotalGrossCleared != 1650 {
		t.Fatalf("expected 1650 total gross cleared, got %d", res.TotalGrossCleared)
	}
	if !res.Conserved || res.MaxNetDrift != 0 {
		t.Fatalf("conservation failed: %+v", res)
	}
	after := NetPositions(updated)
	if !VerifyConservation(before, after) {
		t.Fatalf("net positions changed: before=%v after=%v", before, after)
	}
}

func TestDAGZeroCycles(t *testing.T) {
	edges := []Edge{
		{ID: 1, From: "A", To: "B", Amount: 1000, Status: StatusActive},
		{ID: 2, From: "B", To: "C", Amount: 2000, Status: StatusActive},
		{ID: 3, From: "C", To: "D", Amount: 3000, Status: StatusActive},
		{ID: 4, From: "A", To: "C", Amount: 500, Status: StatusActive},
		{ID: 5, From: "B", To: "D", Amount: 750, Status: StatusActive},
	}

	before := NetPositions(edges)
	updated, res := ClearAllCycles(edges, DefaultMaxRounds, DefaultMaxDepth)

	if len(res.Cycles) != 0 || res.TotalGrossCleared != 0 {
		t.Fatalf("expected 0 cycles on DAG, got %+v", res)
	}
	if res.EdgesFullyCleared != 0 || res.EdgesPartiallyReduced != 0 || !res.Conserved {
		t.Fatalf("unexpected DAG result: %+v", res)
	}
	for i := range edges {
		if updated[i].Amount != edges[i].Amount {
			t.Fatalf("DAG edge %d unexpectedly modified", edges[i].ID)
		}
	}
	if !VerifyConservation(before, NetPositions(updated)) {
		t.Fatal("DAG conservation mismatch")
	}
}

func TestBilateralTwoCycleAndParallelEdges(t *testing.T) {
	// Multiple parallel invoices A -> B (500 and 300) vs B -> A (650)
	edges := []Edge{
		{ID: 10, From: "Alice", To: "Bob", Amount: 500, Status: StatusActive},
		{ID: 11, From: "Alice", To: "Bob", Amount: 300, Status: StatusActive},
		{ID: 12, From: "Bob", To: "Alice", Amount: 650, Status: StatusActive},
	}

	before := NetPositions(edges)
	updated, res := ClearAllCycles(edges, DefaultMaxRounds, DefaultMaxDepth)

	if len(res.Cycles) != 2 {
		t.Fatalf("expected 2 bilateral clearing rounds across parallel edges, got %d", len(res.Cycles))
	}
	// Round 1: 500*2 = 1000; Round 2: 150*2 = 300 => 1300 total gross cleared!
	if res.TotalGrossCleared != 1300 {
		t.Fatalf("expected 1300 gross cleared, got %d", res.TotalGrossCleared)
	}
	if updated[0].Amount != 0 || updated[1].Amount != 150 || updated[2].Amount != 0 {
		t.Fatalf("unexpected remaining amounts: %+v", updated)
	}
	if !VerifyConservation(before, NetPositions(updated)) {
		t.Fatal("parallel-edge bilateral netting violated conservation")
	}
}

func TestDeterminismAcrossInputPermutations(t *testing.T) {
	forward := []Edge{
		{ID: 1, From: "N1", To: "N2", Amount: 400, Status: StatusActive},
		{ID: 2, From: "N2", To: "N3", Amount: 300, Status: StatusActive},
		{ID: 3, From: "N3", To: "N1", Amount: 500, Status: StatusActive},
		{ID: 4, From: "N2", To: "N4", Amount: 250, Status: StatusActive},
		{ID: 5, From: "N4", To: "N1", Amount: 250, Status: StatusActive},
	}
	reversed := []Edge{
		forward[4], forward[3], forward[2], forward[1], forward[0],
	}

	_, resA := ClearAllCycles(forward, DefaultMaxRounds, DefaultMaxDepth)
	_, resB := ClearAllCycles(reversed, DefaultMaxRounds, DefaultMaxDepth)

	if resA.TotalGrossCleared != resB.TotalGrossCleared || len(resA.Cycles) != len(resB.Cycles) {
		t.Fatalf("non-deterministic clearing: A=%+v B=%+v", resA, resB)
	}
	for i := range resA.Cycles {
		if resA.Cycles[i].Bottleneck != resB.Cycles[i].Bottleneck || len(resA.Cycles[i].EdgeIDs) != len(resB.Cycles[i].EdgeIDs) {
			t.Fatalf("cycle %d diverged: A=%+v B=%+v", i, resA.Cycles[i], resB.Cycles[i])
		}
		for j := range resA.Cycles[i].EdgeIDs {
			if resA.Cycles[i].EdgeIDs[j] != resB.Cycles[i].EdgeIDs[j] {
				t.Fatalf("cycle %d edge %d diverged: %d vs %d", i, j, resA.Cycles[i].EdgeIDs[j], resB.Cycles[i].EdgeIDs[j])
			}
		}
	}
}

func TestMaxDepthAndMaxRoundsBounds(t *testing.T) {
	// 5-node cycle
	edges := []Edge{
		{ID: 1, From: "A", To: "B", Amount: 100, Status: StatusActive},
		{ID: 2, From: "B", To: "C", Amount: 100, Status: StatusActive},
		{ID: 3, From: "C", To: "D", Amount: 100, Status: StatusActive},
		{ID: 4, From: "D", To: "E", Amount: 100, Status: StatusActive},
		{ID: 5, From: "E", To: "A", Amount: 100, Status: StatusActive},
	}

	// With maxDepth=4, a 5-edge cycle must NOT be extracted.
	_, resShort := ClearAllCycles(edges, DefaultMaxRounds, 4)
	if len(resShort.Cycles) != 0 {
		t.Fatalf("expected 0 cycles when maxDepth=4 < cycleLen=5, got %d", len(resShort.Cycles))
	}

	// With maxDepth=5, the 5-edge cycle clears completely.
	_, resFull := ClearAllCycles(edges, DefaultMaxRounds, 5)
	if len(resFull.Cycles) != 1 || resFull.TotalGrossCleared != 500 {
		t.Fatalf("expected 1 cycle clearing 500 when maxDepth=5, got %+v", resFull)
	}

	// Verify maxRounds=1 stops cleanly after 1 cycle on a 2-cycle figure-8.
	fig8 := []Edge{
		{ID: 1, From: "A", To: "B", Amount: 100, Status: StatusActive},
		{ID: 2, From: "B", To: "A", Amount: 100, Status: StatusActive},
		{ID: 3, From: "C", To: "D", Amount: 100, Status: StatusActive},
		{ID: 4, From: "D", To: "C", Amount: 100, Status: StatusActive},
	}
	_, resBounded := ClearAllCycles(fig8, 1, DefaultMaxDepth)
	if len(resBounded.Cycles) != 1 || !resBounded.Conserved {
		t.Fatalf("expected exactly 1 cycle with maxRounds=1, got %+v", resBounded)
	}
}

func TestOverflowBoundaryAndComputeStats(t *testing.T) {
	// Large int64 values (~1e17) well above int32/js-safe range, verifying zero overflow!
	const huge = int64(1_000_000_000_000_000_000) // 1e18 ugnot
	edges := []Edge{
		{ID: 1, From: "WhaleA", To: "WhaleB", Amount: huge, Status: StatusActive},
		{ID: 2, From: "WhaleB", To: "WhaleC", Amount: huge - 50, Status: StatusActive},
		{ID: 3, From: "WhaleC", To: "WhaleA", Amount: huge, Status: StatusActive},
	}
	before := NetPositions(edges)
	updated, res := ClearAllCycles(edges, DefaultMaxRounds, DefaultMaxDepth)
	if !res.Conserved || res.Cycles[0].Bottleneck != huge-50 {
		t.Fatalf("unexpected large-value result: %+v", res)
	}
	if !VerifyConservation(before, NetPositions(updated)) {
		t.Fatal("large-value conservation failed")
	}

	// ComputeStats near maxInt64 without int64 multiplication overflow.
	statsLarge := ComputeStats(huge*3, huge*2, huge)
	if statsLarge.LiquiditySavedBps < 6665 || statsLarge.LiquiditySavedBps > 6667 {
		t.Fatalf("expected ~6666 bps on huge values, got %d", statsLarge.LiquiditySavedBps)
	}

	// Exact stats on 15.5 GNOT gross, 12.0 GNOT cycle-cleared, 3.5 GNOT cash-settled:
	// 12,000,000 * 10000 / 15,500,000 = 7741 bps (77.41%).
	stats := ComputeStats(15_500_000, 12_000_000, 3_500_000)
	if stats.LiquiditySavedBps != 7741 || stats.ClearRatioOfGrossBps != 7741 || stats.OpenResidual != 0 {
		t.Fatalf("unexpected ComputeStats: %+v", stats)
	}

	// Zero-division guard.
	zeroStats := ComputeStats(0, 0, 0)
	if zeroStats.LiquiditySavedBps != 0 || zeroStats.ClearRatioOfGrossBps != 0 {
		t.Fatalf("unexpected zero stats: %+v", zeroStats)
	}
}

func TestConservationFailureDetection(t *testing.T) {
	before := map[string]int64{"Alice": 100, "Bob": -100}
	tampered := map[string]int64{"Alice": 101, "Bob": -100}

	if VerifyConservation(before, tampered) {
		t.Fatal("VerifyConservation failed to detect 1 ugnot drift")
	}
	if drift := MaxNetDrift(before, tampered); drift != 1 {
		t.Fatalf("expected drift=1, got %d", drift)
	}
	if !VerifyConservation(before, map[string]int64{"Alice": 100, "Bob": -100, "Carol": 0}) {
		t.Fatal("zero-balance extra node should still satisfy conservation")
	}
}

func TestTenNodeMultiCycleStressConservation(t *testing.T) {
	// 10-node complex guild clearing network with interlocking 2-, 3-, 4-, 5-cycles + residual tails.
	edges := []Edge{
		{ID: 1, From: "N0", To: "N1", Amount: 4_500_000, Status: StatusActive},
		{ID: 2, From: "N1", To: "N2", Amount: 3_200_000, Status: StatusActive},
		{ID: 3, From: "N2", To: "N3", Amount: 5_100_000, Status: StatusActive},
		{ID: 4, From: "N3", To: "N4", Amount: 2_800_000, Status: StatusActive},
		{ID: 5, From: "N4", To: "N0", Amount: 4_000_000, Status: StatusActive},
		{ID: 6, From: "N2", To: "N0", Amount: 1_500_000, Status: StatusActive},
		{ID: 7, From: "N4", To: "N5", Amount: 3_600_000, Status: StatusActive},
		{ID: 8, From: "N5", To: "N6", Amount: 4_100_000, Status: StatusActive},
		{ID: 9, From: "N6", To: "N7", Amount: 2_900_000, Status: StatusActive},
		{ID: 10, From: "N7", To: "N8", Amount: 3_300_000, Status: StatusActive},
		{ID: 11, From: "N8", To: "N9", Amount: 2_500_000, Status: StatusActive},
		{ID: 12, From: "N9", To: "N4", Amount: 3_100_000, Status: StatusActive},
		{ID: 13, From: "N6", To: "N4", Amount: 1_200_000, Status: StatusActive},
		{ID: 14, From: "N7", To: "N5", Amount: 1_800_000, Status: StatusActive},
		{ID: 15, From: "N9", To: "N1", Amount: 900_000, Status: StatusActive},
		{ID: 16, From: "N3", To: "N7", Amount: 2_200_000, Status: StatusActive},
		{ID: 17, From: "N8", To: "N2", Amount: 1_700_000, Status: StatusActive},
		{ID: 18, From: "N5", To: "N3", Amount: 1_400_000, Status: StatusActive},
		{ID: 19, From: "N1", To: "N6", Amount: 1_100_000, Status: StatusActive},
		{ID: 20, From: "N0", To: "N9", Amount: 800_000, Status: StatusActive},
		{ID: 21, From: "N9", To: "N0", Amount: 600_000, Status: StatusActive}, // bilateral 2-cycle with ID 20
	}

	before := NetPositions(edges)
	var sumBefore int64
	for _, v := range before {
		sumBefore += v
	}
	if sumBefore != 0 {
		t.Fatalf("closed ledger sum(net_before) must be 0, got %d", sumBefore)
	}

	updated, res := ClearAllCycles(edges, 128, DefaultMaxDepth)
	if len(res.Cycles) < 5 {
		t.Fatalf("expected >=5 cycles cleared on dense 10-node graph, got %d", len(res.Cycles))
	}
	if res.TotalGrossCleared <= 20_000_000 {
		t.Fatalf("expected substantial gross debt cleared, got %d", res.TotalGrossCleared)
	}
	if !res.Conserved || res.MaxNetDrift != 0 {
		t.Fatalf("stress conservation failed: %+v", res)
	}

	after := NetPositions(updated)
	var sumAfter int64
	for k, vBefore := range before {
		vAfter := after[k]
		if vAfter != vBefore {
			t.Fatalf("node %s net drifted: before=%d after=%d", k, vBefore, vAfter)
		}
		sumAfter += vAfter
	}
	if sumAfter != 0 {
		t.Fatalf("closed ledger sum(net_after) must be 0, got %d", sumAfter)
	}

	// Confirm the residual graph is now strictly acyclic (DAG) within maxDepth!
	remIDs, _, remBN := FindNextCycle(updated, DefaultMaxDepth)
	if len(remIDs) != 0 || remBN != 0 {
		t.Fatalf("residual graph still contains cycle %v (bn=%d)", remIDs, remBN)
	}
}
