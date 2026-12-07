package guildrules

import "testing"

func TestSplitPayout(t *testing.T) {
	net, fee := SplitPayout(10000000, 200) // 10 GNOT, 2% hearth fee
	if net != 9800000 || fee != 200000 {
		t.Fatalf("unexpected split: net=%d fee=%d", net, fee)
	}
	netZero, feeZero := SplitPayout(500000, 0)
	if netZero != 500000 || feeZero != 0 {
		t.Fatalf("unexpected zero-fee split: net=%d fee=%d", netZero, feeZero)
	}
}

func TestComputeTierAndBadge(t *testing.T) {
	if tier := ComputeTier(0, 0, 0); tier != "Apprentice" {
		t.Fatalf("expected Apprentice, got %s", tier)
	}
	if tier := ComputeTier(1, 5000000, 50); tier != "Journeyman" {
		t.Fatalf("expected Journeyman, got %s", tier)
	}
	if tier := ComputeTier(3, 9000000, 45); tier != "Master Artisan" {
		t.Fatalf("expected Master Artisan, got %s", tier)
	}
	if tier := ComputeTier(6, 30000000, 48); tier != "Ember Legend" {
		t.Fatalf("expected Ember Legend, got %s", tier)
	}
	if badge := RenderBadge("Ember Legend"); badge != "[Ember Legend]" {
		t.Fatalf("unexpected badge: %s", badge)
	}
}

func TestValidateAndFormat(t *testing.T) {
	if msg := ValidateBountySpec("Build MCP Tool", "AI-MCP", "Working stdio JSON-RPC server", 2000000); msg != "" {
		t.Fatalf("expected valid spec, got: %s", msg)
	}
	if msg := ValidateBountySpec("Hi", "Realm", "Valid criteria", 2000000); msg == "" {
		t.Fatalf("expected short title rejection")
	}
	if msg := ValidateBountySpec("Audit Realm", "InvalidCat", "Valid criteria", 2000000); msg == "" {
		t.Fatalf("expected invalid category rejection")
	}
	if g := FormatGnot(12500000); g != "12.50 GNOT" {
		t.Fatalf("expected 12.50 GNOT, got %s", g)
	}
	if esc := EscapeJSON("hello \"tavern\"\nline2"); esc != `hello \"tavern\"\nline2` {
		t.Fatalf("unexpected escaped JSON: %s", esc)
	}
}
