package vesparseal

import (
	"strings"
	"testing"
)

func TestFormatGNOT(t *testing.T) {
	if got := FormatGNOT(5_000_000); got != "5 GNOT" {
		t.Fatalf("expected '5 GNOT', got %q", got)
	}
	if got := FormatGNOT(2_500_000); got != "2.5 GNOT" {
		t.Fatalf("expected '2.5 GNOT', got %q", got)
	}
	if got := FormatGNOT(50_000); got != "0.05 GNOT" {
		t.Fatalf("expected '0.05 GNOT', got %q", got)
	}
}

func TestStatusLabel(t *testing.T) {
	if got := StatusLabel(1_000_000, true); got != "ESCROW VERIFIED" {
		t.Fatalf("expected ESCROW VERIFIED, got %q", got)
	}
	if got := StatusLabel(0, true); got != "UNFUNDED" {
		t.Fatalf("expected UNFUNDED, got %q", got)
	}
	if got := StatusLabel(1_000_000, false); got != "UNFUNDED" {
		t.Fatalf("expected UNFUNDED, got %q", got)
	}
}

func TestRenderSealAndInlineBadge(t *testing.T) {
	b := Badge{
		ProtocolName: "FluxDEX AMM",
		BountyID:     1,
		LockedUGNOT:  10_000_000,
		PaidOnTime:   2,
		Active:       true,
	}

	inline := RenderInlineBadge(b)
	if !strings.Contains(inline, "ESCROW VERIFIED") || !strings.Contains(inline, "10 GNOT") {
		t.Fatalf("unexpected inline badge: %s", inline)
	}
	if !strings.Contains(inline, DefaultEscrowPath+":bounty/1") {
		t.Fatalf("expected canonical bounty link in inline badge: %s", inline)
	}

	seal := RenderSeal(b)
	if !strings.Contains(seal, "Vespar Security Seal — ESCROW VERIFIED") {
		t.Fatalf("missing seal header: %s", seal)
	}
	if !strings.Contains(seal, "FluxDEX AMM") || !strings.Contains(seal, "2 verified payout(s)") {
		t.Fatalf("missing metadata in seal: %s", seal)
	}
}
