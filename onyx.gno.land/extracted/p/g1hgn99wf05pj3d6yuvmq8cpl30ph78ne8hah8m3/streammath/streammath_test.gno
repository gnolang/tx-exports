package streammath

import (
	"math"
	"strings"
	"testing"
)

func TestValidateSchedule(t *testing.T) {
	if msg := ValidateSchedule(1_000_000, 1000, 1000, 2000, 0); msg != "" {
		t.Fatalf("expected valid linear schedule, got: %s", msg)
	}
	if msg := ValidateSchedule(1_000_000, 1000, 1500, 2000, 4); msg != "" {
		t.Fatalf("expected valid cliff+stepped schedule, got: %s", msg)
	}

	cases := []struct {
		name                             string
		deposit, start, cliff, end, step int64
		wantSubstr                       string
	}{
		{"zero deposit", 0, 100, 100, 200, 0, "deposit"},
		{"negative deposit", -5, 100, 100, 200, 0, "deposit"},
		{"negative start", 100, -1, 0, 200, 0, "start"},
		{"end equals start", 100, 200, 200, 200, 0, "end"},
		{"end before start", 100, 200, 200, 100, 0, "end"},
		{"cliff before start", 100, 200, 199, 300, 0, "cliff"},
		{"cliff after end", 100, 200, 301, 300, 0, "cliff"},
		{"negative steps", 100, 200, 200, 300, -1, "steps"},
		{"steps exceed duration", 100, 200, 200, 210, 11, "steps"},
	}
	for _, tc := range cases {
		msg := ValidateSchedule(tc.deposit, tc.start, tc.cliff, tc.end, tc.step)
		if !strings.Contains(msg, tc.wantSubstr) {
			t.Fatalf("%s: expected error containing %q, got %q", tc.name, tc.wantSubstr, msg)
		}
	}
}

func TestVestedAmount_LinearAndCliffBoundaries(t *testing.T) {
	const (
		deposit = int64(1_000_000)
		start   = int64(1000)
		cliff   = int64(1250) // 25% cliff
		end     = int64(2000)
	)

	// Pre-start and pre-cliff strictly zero.
	if got := VestedAmount(deposit, start, cliff, end, 0, 999); got != 0 {
		t.Fatalf("t < start: want 0, got %d", got)
	}
	if got := VestedAmount(deposit, start, cliff, end, 0, 1000); got != 0 {
		t.Fatalf("t == start < cliff: want 0, got %d", got)
	}
	if got := VestedAmount(deposit, start, cliff, end, 0, 1249); got != 0 {
		t.Fatalf("t == cliff-1: want 0, got %d", got)
	}

	// Exact cliff jump to 25%.
	if got := VestedAmount(deposit, start, cliff, end, 0, 1250); got != 250_000 {
		t.Fatalf("t == cliff: want 250000, got %d", got)
	}

	// Midpoint and end + post-end clamp.
	if got := VestedAmount(deposit, start, cliff, end, 0, 1500); got != 500_000 {
		t.Fatalf("t == mid: want 500000, got %d", got)
	}
	if got := VestedAmount(deposit, start, cliff, end, 0, 2000); got != deposit {
		t.Fatalf("t == end: want %d, got %d", deposit, got)
	}
	if got := VestedAmount(deposit, start, cliff, end, 0, 9999); got != deposit {
		t.Fatalf("t > end: want %d, got %d", deposit, got)
	}
}

func TestVestedAmount_SteppedMilestones(t *testing.T) {
	// 4 equal quarterly milestones over 400s for 1,000,000 ugnot -> 250,000 per step.
	const (
		deposit = int64(1_000_000)
		start   = int64(1000)
		end     = int64(1400)
		steps   = int64(4)
	)

	checks := []struct {
		now  int64
		want int64
	}{
		{1000, 0},
		{1099, 0},
		{1100, 250_000},
		{1199, 250_000},
		{1200, 500_000},
		{1299, 500_000},
		{1300, 750_000},
		{1399, 750_000},
		{1400, 1_000_000},
		{1500, 1_000_000},
	}
	for _, c := range checks {
		got := VestedAmount(deposit, start, start, end, steps, c.now)
		if got != c.want {
			t.Fatalf("stepped at t=%d: want %d, got %d", c.now, c.want, got)
		}
	}
}

func TestSplitOnCancel_ZeroDustConservation(t *testing.T) {
	// Odd prime deposit & prime duration to stress integer division rounding.
	const (
		deposit = int64(999_999_937)
		start   = int64(10_000)
		cliff   = int64(10_131)
		end     = int64(10_997)
	)

	// Sweep across every boundary & sample timestamp for both linear and stepped modes.
	modes := []int64{0, 7}
	for _, steps := range modes {
		var withdrawn int64 = 0
		for now := start - 5; now <= end+5; now += 13 {
			// Simulate partial withdrawal along the way.
			avail := WithdrawableAmount(deposit, withdrawn, start, cliff, end, steps, now)
			if avail > 3 {
				withdrawn += avail / 3
			}

			payout, refund := SplitOnCancel(deposit, withdrawn, start, cliff, end, steps, now)
			if payout < 0 || refund < 0 {
				t.Fatalf("negative split at t=%d steps=%d: payout=%d refund=%d", now, steps, payout, refund)
			}
			if withdrawn+payout+refund != deposit {
				t.Fatalf("dust violation at t=%d steps=%d: %d + %d + %d != %d",
					now, steps, withdrawn, payout, refund, deposit)
			}
		}
	}
}

func TestMulDiv_MaxInt64OverflowSafe(t *testing.T) {
	// Direct int64 multiplication of MaxInt64 * (duration - 1) would wrap catastrophically.
	const (
		hugeDeposit = int64(math.MaxInt64)
		start       = int64(1_700_000_000)
		duration    = int64(31_536_000) // 1 year in seconds
		end         = start + duration
	)

	// Halfway through 1 year at MaxInt64 deposit.
	mid := VestedAmount(hugeDeposit, start, start, end, 0, start+duration/2)
	wantMid := hugeDeposit / 2
	if mid != wantMid {
		t.Fatalf("MaxInt64 midpoint: want %d, got %d", wantMid, mid)
	}

	// 1 second before end at MaxInt64 deposit.
	almost := VestedAmount(hugeDeposit, start, start, end, 0, end-1)
	if almost >= hugeDeposit || almost <= hugeDeposit-hugeDeposit/duration-2 {
		t.Fatalf("MaxInt64 end-1 out of expected tight range: got %d", almost)
	}

	// Conservation on cancel at MaxInt64.
	payout, refund := SplitOnCancel(hugeDeposit, 0, start, start, end, 0, end-1)
	if payout+refund != hugeDeposit {
		t.Fatalf("MaxInt64 conservation failed: %d + %d != %d", payout, refund, hugeDeposit)
	}
}

func TestRenderingAndFormattingHelpers(t *testing.T) {
	if got := FormatUgnot(0); got != "0.000000 GNOT" {
		t.Fatalf("FormatUgnot(0) = %q", got)
	}
	if got := FormatUgnot(1_500_000); got != "1.500000 GNOT" {
		t.Fatalf("FormatUgnot(1.5M) = %q", got)
	}
	if got := FormatUgnot(42); got != "0.000042 GNOT" {
		t.Fatalf("FormatUgnot(42) = %q", got)
	}

	bar := RenderBar(500, 1000, 10)
	if bar != "[█████░░░░░] 50.00%" {
		t.Fatalf("RenderBar(500,1000,10) = %q", bar)
	}

	spark := RenderSparkline(1_000_000, 1000, 1250, 2000, 0, 1500, 8)
	if !strings.Contains(spark, "|") || len(spark) == 0 {
		t.Fatalf("RenderSparkline missing cursor or empty: %q", spark)
	}

	if got := ScheduleKind(100, 100, 0); got != "Linear" {
		t.Fatalf("ScheduleKind linear = %q", got)
	}
	if got := ScheduleKind(100, 150, 0); got != "Cliff + Linear" {
		t.Fatalf("ScheduleKind cliff+linear = %q", got)
	}
	if got := ScheduleKind(100, 100, 4); got != "Stepped" {
		t.Fatalf("ScheduleKind stepped = %q", got)
	}
	if got := ScheduleKind(100, 150, 4); got != "Cliff + Stepped" {
		t.Fatalf("ScheduleKind cliff+stepped = %q", got)
	}

	escaped := EscapeJSON("hello \"world\"\n\\tab\t")
	wantEsc := `hello \"world\"\n\\tab\t`
	if escaped != wantEsc {
		t.Fatalf("EscapeJSON = %q, want %q", escaped, wantEsc)
	}
}

func TestVestedAmount_CliffPlusSteppedCombination(t *testing.T) {
	// 1,000,000 ugnot over 1000s, 5 steps (200s each -> 200,000/step), cliff at 400s (step 2).
	const (
		deposit = int64(1_000_000)
		start   = int64(1000)
		cliff   = int64(1400)
		end     = int64(2000)
		steps   = int64(5)
	)
	// Before cliff, even after step 1 (t=1200..1399), vested MUST remain 0.
	if got := VestedAmount(deposit, start, cliff, end, steps, 1200); got != 0 {
		t.Fatalf("step 1 before cliff: want 0, got %d", got)
	}
	if got := VestedAmount(deposit, start, cliff, end, steps, 1399); got != 0 {
		t.Fatalf("cliff-1: want 0, got %d", got)
	}
	// At cliff (t=1400), 2 steps have elapsed -> 400,000 unlocks immediately.
	if got := VestedAmount(deposit, start, cliff, end, steps, 1400); got != 400_000 {
		t.Fatalf("at cliff: want 400000, got %d", got)
	}
	// At t=1599, still 2 steps -> 400,000. At t=1600 -> 600,000.
	if got := VestedAmount(deposit, start, cliff, end, steps, 1599); got != 400_000 {
		t.Fatalf("before step 3: want 400000, got %d", got)
	}
	if got := VestedAmount(deposit, start, cliff, end, steps, 1600); got != 600_000 {
		t.Fatalf("at step 3: want 600000, got %d", got)
	}
}

func TestVestedAmount_MonotonicityInvariant(t *testing.T) {
	const (
		deposit = int64(1_234_567)
		start   = int64(500)
		cliff   = int64(610)
		end     = int64(1000)
	)
	for _, steps := range []int64{0, 1, 3, 10} {
		var prev int64 = 0
		for now := start - 10; now <= end+10; now++ {
			cur := VestedAmount(deposit, start, cliff, end, steps, now)
			if cur < prev || cur > deposit {
				t.Fatalf("monotonicity/bounds violated at steps=%d t=%d: prev=%d cur=%d", steps, now, prev, cur)
			}
			prev = cur
		}
		if prev != deposit {
			t.Fatalf("did not converge to deposit for steps=%d: got %d", steps, prev)
		}
	}
}

func TestWithdrawableAmount_ExactAndClamped(t *testing.T) {
	if got := WithdrawableAmount(1000, 0, 100, 100, 200, 0, 150); got != 500 {
		t.Fatalf("want 500, got %d", got)
	}
	if got := WithdrawableAmount(1000, 500, 100, 100, 200, 0, 150); got != 0 {
		t.Fatalf("want 0 when fully withdrawn to date, got %d", got)
	}
	if got := WithdrawableAmount(1000, 600, 100, 100, 200, 0, 150); got != 0 {
		t.Fatalf("want 0 when withdrawn exceeds vested, got %d", got)
	}
}

func TestMulDiv_BoundaryIdentities(t *testing.T) {
	if got := MulDiv(0, math.MaxInt64, 1); got != 0 {
		t.Fatalf("0 * x / 1: want 0, got %d", got)
	}
	if got := MulDiv(math.MaxInt64, 1, 1); got != math.MaxInt64 {
		t.Fatalf("MaxInt64 * 1 / 1: want MaxInt64, got %d", got)
	}
	if got := MulDiv(math.MaxInt64, math.MaxInt64, math.MaxInt64); got != math.MaxInt64 {
		t.Fatalf("MaxInt64 * MaxInt64 / MaxInt64: want MaxInt64, got %d", got)
	}
	if got := ProgressBps(0, 1000); got != 0 {
		t.Fatalf("ProgressBps(0, 1000) = %d", got)
	}
	if got := ProgressBps(2000, 1000); got != MaxBps {
		t.Fatalf("ProgressBps(2000, 1000) = %d", got)
	}
}
