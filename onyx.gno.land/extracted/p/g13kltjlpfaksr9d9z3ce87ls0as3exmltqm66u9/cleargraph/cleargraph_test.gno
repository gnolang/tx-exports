package cleargraph

import (
	"math"
	"testing"
)

func TestTriangleClearingAndConservation(t *testing.T) {
	g := New()
	// Alice owes Bob 100, Bob owes Carol 150, Carol owes Alice 80.
	if err := g.AddEdge("alice", "bob", 100); err != nil {
		t.Fatalf("AddEdge failed: %v", err)
	}
	if err := g.AddEdge("bob", "carol", 150); err != nil {
		t.Fatalf("AddEdge failed: %v", err)
	}
	if err := g.AddEdge("carol", "alice", 80); err != nil {
		t.Fatalf("AddEdge failed: %v", err)
	}

	beforeNet, err := g.AllNetPositions()
	if err != nil {
		t.Fatalf("AllNetPositions before: %v", err)
	}

	report, err := g.ClearGreedy(10, 8)
	if err != nil {
		t.Fatalf("ClearGreedy failed: %v", err)
	}

	if len(report.Steps) != 1 {
		t.Fatalf("expected 1 clearing step, got %d", len(report.Steps))
	}
	if report.TotalBottleneck != 80 {
		t.Fatalf("expected bottleneck 80, got %d", report.TotalBottleneck)
	}
	if report.TotalLiquiditySaved != 240 {
		t.Fatalf("expected 240 liquidity saved, got %d", report.TotalLiquiditySaved)
	}
	if report.GrossDebtBefore != 330 || report.GrossDebtAfter != 90 {
		t.Fatalf("expected gross debt 330 -> 90, got %d -> %d", report.GrossDebtBefore, report.GrossDebtAfter)
	}

	// Residual edges: alice->bob=20, bob->carol=70, carol->alice=0.
	if g.Weight("alice", "bob") != 20 || g.Weight("bob", "carol") != 70 || g.Weight("carol", "alice") != 0 {
		t.Fatalf("unexpected residual weights: ab=%d bc=%d ca=%d",
			g.Weight("alice", "bob"), g.Weight("bob", "carol"), g.Weight("carol", "alice"))
	}

	afterNet, err := g.AllNetPositions()
	if err != nil {
		t.Fatalf("AllNetPositions after: %v", err)
	}
	if !VerifyConservation(beforeNet, afterNet) {
		t.Fatalf("net position conservation violated! before=%v after=%v", beforeNet, afterNet)
	}
}

func TestBilateralAndFigureEightCycles(t *testing.T) {
	g := New()
	// Figure-8 sharing node B:
	// Loop 1: A -> B (50), B -> C (50), C -> A (50) => saves 150
	// Loop 2: B -> D (90), D -> E (90), E -> B (90) => saves 270 (picked first!)
	// Plus bilateral offset: D -> F (30), F -> D (20) => saves 40
	edges := []struct {
		u, v string
		w    int64
	}{
		{"a", "b", 50},
		{"b", "c", 50},
		{"c", "a", 50},
		{"b", "d", 90},
		{"d", "e", 90},
		{"e", "b", 90},
		{"d", "f", 30},
		{"f", "d", 20},
	}
	for _, e := range edges {
		if err := g.AddEdge(e.u, e.v, e.w); err != nil {
			t.Fatalf("AddEdge(%s->%s): %v", e.u, e.v, err)
		}
	}

	beforeNet, _ := g.AllNetPositions()
	report, err := g.ClearGreedy(10, 8)
	if err != nil {
		t.Fatalf("ClearGreedy failed: %v", err)
	}

	if len(report.Steps) != 3 {
		t.Fatalf("expected 3 clearing steps, got %d", len(report.Steps))
	}
	// Step 0 must pick b->d->e (270 saved) before a->b->c (150) and d->f (40).
	if report.Steps[0].LiquiditySaved != 270 {
		t.Fatalf("expected highest-impact cycle first (270), got %d", report.Steps[0].LiquiditySaved)
	}
	if report.TotalLiquiditySaved != 460 {
		t.Fatalf("expected total saved 460, got %d", report.TotalLiquiditySaved)
	}
	if report.GrossDebtAfter != 10 {
		t.Fatalf("expected residual gross debt 10 (d->f), got %d", report.GrossDebtAfter)
	}

	afterNet, _ := g.AllNetPositions()
	if !VerifyConservation(beforeNet, afterNet) {
		t.Fatalf("conservation violated on figure-8 graph")
	}
}

func TestValidationAndOverflowGuards(t *testing.T) {
	g := New()
	if err := g.AddEdge("", "b", 10); err != ErrEmptyNode {
		t.Fatalf("expected ErrEmptyNode, got %v", err)
	}
	if err := g.AddEdge("a", "a", 10); err != ErrSelfLoop {
		t.Fatalf("expected ErrSelfLoop, got %v", err)
	}
	if err := g.AddEdge("a", "b", 0); err != ErrNonPositiveAmt {
		t.Fatalf("expected ErrNonPositiveAmt for 0, got %v", err)
	}
	if err := g.AddEdge("a", "b", -5); err != ErrNonPositiveAmt {
		t.Fatalf("expected ErrNonPositiveAmt for negative, got %v", err)
	}

	if err := g.AddEdge("a", "b", math.MaxInt64-10); err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if err := g.AddEdge("a", "b", 11); err != ErrOverflow {
		t.Fatalf("expected ErrOverflow, got %v", err)
	}
}

func TestAcyclicGraphIsNoOp(t *testing.T) {
	g := New()
	_ = g.AddEdge("a", "b", 100)
	_ = g.AddEdge("b", "c", 200)
	_ = g.AddEdge("a", "c", 50)

	if _, ok := g.FindBestCycle(8); ok {
		t.Fatalf("expected no cycle in DAG")
	}
	report, err := g.ClearGreedy(5, 8)
	if err != nil {
		t.Fatalf("ClearGreedy on DAG failed: %v", err)
	}
	if len(report.Steps) != 0 || report.TotalLiquiditySaved != 0 || report.GrossDebtAfter != 350 {
		t.Fatalf("unexpected report on DAG: %+v", report)
	}
}

func TestDeterminismAcrossInsertionOrders(t *testing.T) {
	g1 := New()
	_ = g1.AddEdge("a", "b", 100)
	_ = g1.AddEdge("b", "c", 100)
	_ = g1.AddEdge("c", "a", 100)
	_ = g1.AddEdge("b", "d", 100)
	_ = g1.AddEdge("d", "a", 100)

	g2 := New()
	_ = g2.AddEdge("d", "a", 100)
	_ = g2.AddEdge("b", "d", 100)
	_ = g2.AddEdge("c", "a", 100)
	_ = g2.AddEdge("b", "c", 100)
	_ = g2.AddEdge("a", "b", 100)

	c1, ok1 := g1.FindBestCycle(8)
	c2, ok2 := g2.FindBestCycle(8)
	if !ok1 || !ok2 {
		t.Fatalf("expected cycles in both graphs")
	}
	if cycleKey(c1.Nodes) != cycleKey(c2.Nodes) || c1.Bottleneck != c2.Bottleneck {
		t.Fatalf("non-deterministic cycle selection: %v vs %v", c1.Nodes, c2.Nodes)
	}
}
