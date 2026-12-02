package hypercycle

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
)

func TestSeedAndSettleMultilateralCycles(cur realm, t *testing.T) {
	caller := testutils.TestAddress("keeper")
	testing.SetRealm(testing.NewUserRealm(caller))

	n := SeedMultilateralGraph(cross(cur))
	if n != 6 {
		t.Fatalf("expected 6 seeded obligations, got %d", n)
	}

	res := SettleCycles(cross(cur))
	if res.TotalCleared <= 0 || res.CompressionBps < 7000 {
		t.Fatalf("expected high zero-cash compression (>70%%), got %+v", res)
	}
	if len(res.Cycles) < 2 {
		t.Fatalf("expected >=2 intersecting cycles cleared, got %d", len(res.Cycles))
	}

	// Render must contain Base64 SVG chord graph and epoch summary.
	out := Render("")
	if !strings.Contains(out, "data:image/svg+xml;base64,") || !strings.Contains(out, "Clearing Epochs") {
		t.Fatalf("expected Base64 SVG and epoch table in Render")
	}
}
