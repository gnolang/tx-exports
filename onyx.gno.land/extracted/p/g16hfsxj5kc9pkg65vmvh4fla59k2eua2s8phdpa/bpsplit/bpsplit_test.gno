package bpsplit

import "testing"

func TestValidateSplits(t *testing.T) {
	if err := ValidateSplits(nil); err == nil {
		t.Fatal("expected error for empty splits")
	}

	if err := ValidateSplits([]Split{{Address: "", Bps: 10000}}); err == nil {
		t.Fatal("expected error for empty address")
	}

	if err := ValidateSplits([]Split{{Address: "g1alice", Bps: 0}}); err == nil {
		t.Fatal("expected error for non-positive bps")
	}

	dup := []Split{
		{Address: "g1alice", Bps: 5000},
		{Address: "g1alice", Bps: 5000},
	}
	if err := ValidateSplits(dup); err == nil {
		t.Fatal("expected error for duplicate address")
	}

	badTotal := []Split{
		{Address: "g1alice", Bps: 6000},
		{Address: "g1bob", Bps: 3000},
	}
	if err := ValidateSplits(badTotal); err == nil {
		t.Fatal("expected error when bps != 10000")
	}

	valid := []Split{
		{Address: "g1alice", Bps: 6000},
		{Address: "g1bob", Bps: 4000},
	}
	if err := ValidateSplits(valid); err != nil {
		t.Fatalf("unexpected error for valid splits: %v", err)
	}
}

func TestComputePayouts(t *testing.T) {
	splits := []Split{
		{Address: "g1alice", Bps: 3333},
		{Address: "g1bob", Bps: 3333},
		{Address: "g1carol", Bps: 3334},
	}

	payouts, remainder, err := ComputePayouts(100, splits)
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if len(payouts) != 3 {
		t.Fatalf("expected 3 payouts, got %d", len(payouts))
	}
	if payouts[0].Amount != 33 || payouts[1].Amount != 33 || payouts[2].Amount != 33 {
		t.Fatalf("unexpected payout amounts: %+v", payouts)
	}
	if remainder != 1 {
		t.Fatalf("expected remainder 1, got %d", remainder)
	}
}
