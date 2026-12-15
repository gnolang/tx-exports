package tranchemath

import (
	"math"
	"testing"
)

func TestValidateSchedule(t *testing.T) {
	cases := []struct {
		name string
		s    Schedule
		want bool // true = valid
	}{
		{"valid linear no cliff", Schedule{1000, 100, 100, 200}, true},
		{"valid linear with cliff", Schedule{1000, 100, 125, 200}, true},
		{"valid cliff at end (bullet vest)", Schedule{1000, 100, 200, 200}, true},
		{"valid milestone-only zero stream", Schedule{0, 100, 100, 100}, true},
		{"negative stream", Schedule{-1, 100, 100, 200}, false},
		{"negative height", Schedule{100, -1, 0, 10}, false},
		{"end == start with stream", Schedule{100, 100, 100, 100}, false},
		{"end < start", Schedule{100, 200, 200, 100}, false},
		{"cliff before start", Schedule{100, 100, 99, 200}, false},
		{"cliff after end", Schedule{100, 100, 201, 200}, false},
	}
	for _, tc := range cases {
		errStr := ValidateSchedule(tc.s)
		if tc.want && errStr != "" {
			t.Fatalf("%s: expected valid, got error %q", tc.name, errStr)
		}
		if !tc.want && errStr == "" {
			t.Fatalf("%s: expected invalid, got ok", tc.name)
		}
	}
}

func TestMulDivFloorOverflowSafe(t *testing.T) {
	// Near MaxInt64 * large elapsed / large duration — naive a*b would overflow int64!
	bigTotal := int64(math.MaxInt64 / 2)
	half := MulDivFloor(bigTotal, 500000000, 1000000000)
	wantHalf := bigTotal / 2
	if half != wantHalf {
		t.Fatalf("half mismatch: got %d, want %d", half, wantHalf)
	}

	// Exact identity when b == d
	if got := MulDivFloor(math.MaxInt64-7, 123456789, 123456789); got != math.MaxInt64-7 {
		t.Fatalf("identity mismatch: got %d", got)
	}

	// Precision floor behavior
	if got := MulDivFloor(100, 1, 3); got != 33 {
		t.Fatalf("floor(100/3): got %d, want 33", got)
	}
	if got := MulDivFloor(0, 999, 7); got != 0 {
		t.Fatalf("zero numerator: got %d, want 0", got)
	}
	// Large multiplier > denominator where final result still fits in int64
	if got := MulDivFloor(1000000000000, 3, 2); got != 1500000000000 {
		t.Fatalf("1.5x scale mismatch: got %d", got)
	}
}

func TestVestedStreamAtCliffAndLinear(t *testing.T) {
	s := Schedule{
		StreamAmount: 1000000, // 1 GNOT
		StartHeight:  100,
		CliffHeight:  125,
		EndHeight:    200,
	}

	// Before start & before cliff -> strictly 0
	for _, h := range []int64{0, 99, 100, 110, 124} {
		if got := VestedStreamAt(s, h, 0); got != 0 {
			t.Fatalf("height %d: expected 0 before cliff, got %d", h, got)
		}
	}

	// Exactly at cliff (25% through [100, 200]) -> 250,000 ugnot
	if got := VestedStreamAt(s, 125, 0); got != 250000 {
		t.Fatalf("at cliff 125: got %d, want 250000", got)
	}

	// Midpoint 150 -> 500,000 ugnot
	if got := VestedStreamAt(s, 150, 0); got != 500000 {
		t.Fatalf("at 150: got %d, want 500000", got)
	}

	// With 20 paused blocks at height 150 -> effective height 130 -> 300,000 ugnot
	if got := VestedStreamAt(s, 150, 20); got != 300000 {
		t.Fatalf("at 150 with 20 paused: got %d, want 300000", got)
	}

	// At end and past end -> capped at StreamAmount
	if got := VestedStreamAt(s, 200, 0); got != 1000000 {
		t.Fatalf("at end 200: got %d, want 1000000", got)
	}
	if got := VestedStreamAt(s, 999999, 0); got != 1000000 {
		t.Fatalf("past end: got %d, want 1000000", got)
	}
}

func TestSettlementConservationInvariant(t *testing.T) {
	s := Schedule{
		StreamAmount: 7777777,
		StartHeight:  500,
		CliffHeight:  550,
		EndHeight:    1500,
	}
	milestonesTotal := int64(3000000)
	prevVested := int64(0)
	claimed := int64(0)

	for h := int64(480); h <= 1600; h += 13 {
		approved := int64(0)
		if h >= 700 {
			approved = 1000000
		}
		if h >= 1100 {
			approved = 3000000
		}
		st := ComputeSettlement(s, h, 0, milestonesTotal, approved, claimed)

		// Monotonicity of stream vesting
		if st.StreamVested < prevVested {
			t.Fatalf("height %d: vested regressed from %d to %d", h, prevVested, st.StreamVested)
		}
		prevVested = st.StreamVested

		// Exact conservation: claimed + claimable + refundable == totalDeposited
		sum := st.AlreadyClaimed + st.ClaimableNow + st.RefundableOnCancel
		if sum != st.TotalDeposited {
			t.Fatalf("height %d: conservation broken: %d + %d + %d != %d",
				h, st.AlreadyClaimed, st.ClaimableNow, st.RefundableOnCancel, st.TotalDeposited)
		}

		// Simulate periodic claims
		if st.ClaimableNow > 0 && h%2 == 0 {
			claimed += st.ClaimableNow
		}
	}

	// At end with all milestones approved, final claim must exhaust exact total
	final := ComputeSettlement(s, 1600, 0, milestonesTotal, milestonesTotal, claimed)
	if claimed+final.ClaimableNow != s.StreamAmount+milestonesTotal {
		t.Fatalf("final sum mismatch: %d + %d != %d", claimed, final.ClaimableNow, s.StreamAmount+milestonesTotal)
	}
	if final.RefundableOnCancel != 0 {
		t.Fatalf("expected 0 refundable after full vest+approve, got %d", final.RefundableOnCancel)
	}
}

func TestFormattingHelpers(t *testing.T) {
	if got := FormatUgnot(1500000); got != "1.500000 GNOT" {
		t.Fatalf("FormatUgnot(1500000) = %q", got)
	}
	if got := FormatUgnot(42); got != "0.000042 GNOT" {
		t.Fatalf("FormatUgnot(42) = %q", got)
	}
	if got := FormatBps(3750); got != "37.50%" {
		t.Fatalf("FormatBps(3750) = %q", got)
	}
	bar := RenderProgressBar(250, 1000, 20)
	if bar != "[#####---------------] 25.00%" {
		t.Fatalf("RenderProgressBar = %q", bar)
	}
}
