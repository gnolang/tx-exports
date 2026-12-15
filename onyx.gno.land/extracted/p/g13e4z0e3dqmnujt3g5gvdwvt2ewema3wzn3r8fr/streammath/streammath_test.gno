package streammath

import "testing"

func TestPreStartAndPreCliff(t *testing.T) {
	start := int64(1000)
	cliff := int64(1300)
	end := int64(2000)
	total := int64(10000000)

	if v := CalcVested(total, start, cliff, end, 900); v != 0 {
		t.Fatalf("pre-start got %d, want 0", v)
	}
	if v := CalcVested(total, start, cliff, end, 1000); v != 0 {
		t.Fatalf("at-start got %d, want 0", v)
	}
	if v := CalcVested(total, start, cliff, end, 1299); v != 0 {
		t.Fatalf("pre-cliff got %d, want 0", v)
	}
}

func TestExactCliffUnlockJump(t *testing.T) {
	// 1000s total, cliff at 300s (30% unlock right at cliff).
	total := int64(1000000)
	v := CalcVested(total, 1000, 1300, 2000, 1300)
	if v != 300000 {
		t.Fatalf("at cliff got %d, want 300000", v)
	}
}

func TestLinearMidpointAndPostEnd(t *testing.T) {
	total := int64(5000000)
	if v := CalcVested(total, 100, 100, 1100, 600); v != 2500000 {
		t.Fatalf("midpoint got %d, want 2500000", v)
	}
	if v := CalcVested(total, 100, 100, 1100, 1100); v != total {
		t.Fatalf("at end got %d, want %d", v, total)
	}
	if v := CalcVested(total, 100, 100, 1100, 5000); v != total {
		t.Fatalf("post end got %d, want %d", v, total)
	}
}

func TestWithdrawableRespectsWithdrawn(t *testing.T) {
	total := int64(1000000)
	if w := CalcWithdrawable(total, 200000, 0, 0, 1000, 500); w != 300000 {
		t.Fatalf("withdrawable got %d, want 300000", w)
	}
	if w := CalcWithdrawable(total, 600000, 0, 0, 1000, 500); w != 0 {
		t.Fatalf("over-withdrawn got %d, want 0", w)
	}
	if w := CalcWithdrawable(total, total, 0, 0, 1000, 2000); w != 0 {
		t.Fatalf("fully withdrawn got %d, want 0", w)
	}
}

func TestZeroDustConservationAcrossTimestamps(t *testing.T) {
	total := int64(7777777)
	withdrawn := int64(123456)
	start := int64(1700000000)
	cliff := start + 150
	end := start + 997

	for step := int64(-10); step <= 1050; step += 17 {
		now := start + step
		toRec, toSend := CalcCancelSplit(total, withdrawn, start, cliff, end, now)
		if toRec < 0 || toSend < 0 {
			t.Fatalf("negative split at step %d: rec=%d send=%d", step, toRec, toSend)
		}
		if withdrawn+toRec+toSend != total {
			t.Fatalf("conservation failed at step %d: %d+%d+%d != %d", step, withdrawn, toRec, toSend, total)
		}
	}
}

func TestLargeNumbersNoOverflow(t *testing.T) {
	// total * elapsed = 1e14 * 5e8 = 5e22 (> MaxInt64 9.22e18).
	total := int64(100000000000000)
	start := int64(1700000000)
	end := start + 1000000000
	now := start + 500000000
	v := CalcVested(total, start, start, end, now)
	if v != 50000000000000 {
		t.Fatalf("overflow test got %d, want 50000000000000", v)
	}
}

func TestDegenerateInputs(t *testing.T) {
	if v := CalcVested(0, 0, 0, 100, 50); v != 0 {
		t.Fatalf("zero total got %d", v)
	}
	if v := CalcVested(-10, 0, 0, 100, 50); v != 0 {
		t.Fatalf("negative total got %d", v)
	}
	if v := CalcVested(1000, 500, 500, 500, 600); v != 1000 {
		t.Fatalf("zero duration after end got %d", v)
	}
	r, s := CalcCancelSplit(0, 0, 0, 0, 100, 50)
	if r != 0 || s != 0 {
		t.Fatalf("zero split got (%d, %d)", r, s)
	}
}

func TestProgressBps(t *testing.T) {
	if b := ProgressBps(1000, 0); b != 0 {
		t.Fatalf("0%% got %d", b)
	}
	if b := ProgressBps(1000, 250); b != 2500 {
		t.Fatalf("25%% got %d", b)
	}
	if b := ProgressBps(1000, 1500); b != 10000 {
		t.Fatalf("100%% clamp got %d", b)
	}
}

func TestRenderBar(t *testing.T) {
	if got := RenderBar(5000, 10); got != "[█████░░░░░] 50.0%" {
		t.Fatalf("50%% bar got %q", got)
	}
	if got := RenderBar(0, 4); got != "[░░░░] 0.0%" {
		t.Fatalf("0%% bar got %q", got)
	}
	if got := RenderBar(10000, 4); got != "[████] 100.0%" {
		t.Fatalf("100%% bar got %q", got)
	}
}

func TestFormatGNOT(t *testing.T) {
	cases := []struct {
		in   int64
		want string
	}{
		{0, "0 GNOT"},
		{1000000, "1 GNOT"},
		{1500000, "1.5 GNOT"},
		{500, "0.0005 GNOT"},
		{1234567, "1.234567 GNOT"},
		{-250000, "-0.25 GNOT"},
	}
	for _, tc := range cases {
		if got := FormatGNOT(tc.in); got != tc.want {
			t.Fatalf("FormatGNOT(%d) = %q, want %q", tc.in, got, tc.want)
		}
	}
}

func TestCancelBeforeCliffRefundsAll(t *testing.T) {
	toRec, toSend := CalcCancelSplit(5000000, 0, 1000, 1500, 2000, 1499)
	if toRec != 0 || toSend != 5000000 {
		t.Fatalf("pre-cliff cancel got (%d, %d), want (0, 5000000)", toRec, toSend)
	}
}

func TestCancelAfterEndPaysAllToRecipient(t *testing.T) {
	toRec, toSend := CalcCancelSplit(5000000, 1200000, 1000, 1200, 2000, 2500)
	if toRec != 3800000 || toSend != 0 {
		t.Fatalf("post-end cancel got (%d, %d), want (3800000, 0)", toRec, toSend)
	}
}
