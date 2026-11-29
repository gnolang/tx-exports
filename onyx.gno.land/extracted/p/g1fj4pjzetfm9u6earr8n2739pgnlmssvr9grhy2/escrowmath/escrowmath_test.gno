package escrowmath

import "testing"

func TestComputeDisputeSplitConservation(t *testing.T) {
	cases := []struct {
		total      int64
		feeBps     int64
		workerBps  int64
		wantWorker int64
		wantArb    int64
		wantCreate int64
	}{
		{1_000_000, 500, 10000, 950_000, 50_000, 0},
		{1_000_000, 500, 0, 0, 50_000, 950_000},
		{1_000_000, 250, 5000, 487_500, 25_000, 487_500},
		// Prime/odd total to verify zero-dust conservation
		{999_997, 333, 3333, 322_200, 33_299, 644_498},
		{1, 0, 10000, 1, 0, 0},
	}

	for i, tc := range cases {
		got, err := ComputeDisputeSplit(tc.total, tc.feeBps, tc.workerBps)
		if err != nil {
			t.Fatalf("case %d: unexpected error: %v", i, err)
		}
		sum := got.WorkerAmount + got.CreatorAmount + got.ArbiterAmount
		if sum != tc.total {
			t.Fatalf("case %d: conservation violated: sum=%d != total=%d", i, sum, tc.total)
		}
		if got.WorkerAmount != tc.wantWorker || got.ArbiterAmount != tc.wantArb || got.CreatorAmount != tc.wantCreate {
			t.Fatalf("case %d: got %+v, want worker=%d arb=%d creator=%d", i, got, tc.wantWorker, tc.wantArb, tc.wantCreate)
		}
	}
}

func TestComputeDisputeSplitValidation(t *testing.T) {
	if _, err := ComputeDisputeSplit(0, 100, 5000); err == nil {
		t.Fatal("expected error for zero total")
	}
	if _, err := ComputeDisputeSplit(1000, 1001, 5000); err == nil {
		t.Fatal("expected error for arbiterFeeBps > 1000")
	}
	if _, err := ComputeDisputeSplit(1000, 100, 10001); err == nil {
		t.Fatal("expected error for workerShareBps > 10000")
	}
}

func TestTransitionsAndDeadlines(t *testing.T) {
	if !CanTransition(StatusOpen, StatusSettled) || !CanTransition(StatusOpen, StatusDisputed) || !CanTransition(StatusOpen, StatusRefunded) {
		t.Fatal("OPEN transitions should be allowed")
	}
	if CanTransition(StatusSettled, StatusRefunded) || CanTransition(StatusRefunded, StatusSettled) {
		t.Fatal("terminal states must not transition")
	}
	if IsExpired(100, 100) {
		t.Fatal("height == deadline must not be expired")
	}
	if !IsExpired(101, 100) {
		t.Fatal("height > deadline must be expired")
	}
	if BlocksRemaining(90, 100) != 10 || BlocksRemaining(120, 100) != 0 {
		t.Fatal("unexpected BlocksRemaining")
	}
}

func TestValidateProofHashAndFormat(t *testing.T) {
	if err := ValidateProofHash("a7733435cf40429e3b35c36072769df2052b80f1"); err != nil {
		t.Fatalf("valid git sha failed: %v", err)
	}
	if err := ValidateProofHash("0xdeadbeef"); err != nil {
		t.Fatalf("valid prefixed hex failed: %v", err)
	}
	if err := ValidateProofHash("not-a-hex!!"); err == nil {
		t.Fatal("invalid hash should fail")
	}
	got := FormatUGNOT(1_500_000)
	want := "1.500000 GNOT (1500000 ugnot)"
	if got != want {
		t.Fatalf("FormatUGNOT got %q, want %q", got, want)
	}
}
