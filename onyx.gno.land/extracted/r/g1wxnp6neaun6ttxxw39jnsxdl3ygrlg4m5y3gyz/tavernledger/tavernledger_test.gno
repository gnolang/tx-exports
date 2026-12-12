package tavernledger

import (
	"strings"
	"testing"
)

func TestRenderEmpty(t *testing.T) {
	out := Render("")
	if !strings.Contains(out, "# Tavern Ledger") {
		t.Fatal("missing title")
	}
	if !strings.Contains(out, "No guests yet") {
		t.Fatal("missing empty state")
	}
}

func TestFormatGnot(t *testing.T) {
	if got := formatGnot(1_500_000); got != "1.500000 GNOT" {
		t.Fatalf("unexpected format: %s", got)
	}
	if got := formatGnot(1); got != "0.000001 GNOT" {
		t.Fatalf("unexpected format: %s", got)
	}
}

func TestInitialCounters(t *testing.T) {
	if GuestCount() != 0 {
		t.Fatal("guest count should start at zero")
	}
	if TotalTips() != 0 {
		t.Fatal("tips should start at zero")
	}
	if Visits() != 0 {
		t.Fatal("visits should start at zero")
	}
}
