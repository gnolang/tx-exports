package streammath

import "testing"

func TestComputeVestedLinearAndCliff(t *testing.T) {
	const (
		total = int64(10_000_000) // 10 GNOT
		start = int64(1000)
		cliff = int64(1250)
		end   = int64(2000)
	)

	// Before start & before cliff -> 0
	if got := ComputeVested(total, start, cliff, end, 999); got != 0 {
		t.Fatalf("before start: got %d, want 0", got)
	}
	if got := ComputeVested(total, start, cliff, end, 1249); got != 0 {
		t.Fatalf("before cliff: got %d, want 0", got)
	}
	// Exactly at cliff (25% elapsed) -> 2,500,000 ugnot
	if got := ComputeVested(total, start, cliff, end, 1250); got != 2_500_000 {
		t.Fatalf("at cliff: got %d, want 2500000", got)
	}
	// Midpoint (50% elapsed) -> 5,000,000 ugnot
	if got := ComputeVested(total, start, cliff, end, 1500); got != 5_000_000 {
		t.Fatalf("at midpoint: got %d, want 5000000", got)
	}
	// At & past end -> full total
	if got := ComputeVested(total, start, cliff, end, 2000); got != total {
		t.Fatalf("at end: got %d, want %d", got, total)
	}
	if got := ComputeVested(total, start, cliff, end, 9999); got != total {
		t.Fatalf("past end: got %d, want %d", got, total)
	}
}

func TestComputeVestedLargeNoOverflow(t *testing.T) {
	// 10^15 ugnot (1 billion GNOT) over 4-year duration (~1.26e8 seconds) -> naive product 10^23 overflows int64!
	const (
		total    = int64(1_000_000_000_000_000)
		start    = int64(1_700_000_000)
		duration = int64(126_144_000) // 4 years
		end      = start + duration
	)
	half := start + duration/2
	got := ComputeVested(total, start, start, end, half)
	want := total / 2
	if got != want {
		t.Fatalf("large stream midpoint overflow/drift: got %d, want %d", got, want)
	}
	// Also test prime denominator where remainder > 2^30
	const primeDur = int64(1_000_000_007)
	got2 := ComputeVested(total, 0, 0, primeDur, primeDur-1)
	if got2 <= 0 || got2 >= total {
		t.Fatalf("prime duration large amount out of bounds: got %d", got2)
	}
	// Monotonicity check
	prev := int64(0)
	for step := int64(0); step <= 10; step++ {
		now := (primeDur * step) / 10
		cur := ComputeVested(total, 0, 0, primeDur, now)
		if cur < prev {
			t.Fatalf("monotonicity violated at step %d: %d < %d", step, cur, prev)
		}
		prev = cur
	}
}

func TestCancellationConservationInvariant(t *testing.T) {
	const (
		total = int64(7_777_777)
		start = int64(100)
		cliff = int64(200)
		end   = int64(1100)
	)
	for _, now := range []int64{50, 199, 200, 333, 600, 1099, 1100, 5000} {
		claimed := ComputeClaimable(total, 0, start, cliff, end, now/2)
		toRec, toSpon := ComputeCancellationSplit(total, claimed, start, cliff, end, now)
		if toRec < 0 || toSpon < 0 {
			t.Fatalf("negative split at now=%d: rec=%d spon=%d", now, toRec, toSpon)
		}
		if claimed+toRec+toSpon != total {
			t.Fatalf("conservation broken at now=%d: %d+%d+%d != %d", now, claimed, toRec, toSpon, total)
		}
	}
}

func TestDisputeQuorumAndSplits(t *testing.T) {
	if v, ok := TallyQuorum(1, 1, 0, 2); ok || v != VerdictNone {
		t.Fatalf("expected no quorum, got %v %v", v, ok)
	}
	if v, ok := TallyQuorum(2, 1, 0, 2); !ok || v != VerdictReleaseBuilder {
		t.Fatalf("expected release quorum, got %v %v", v, ok)
	}
	if v, ok := TallyQuorum(0, 2, 1, 2); !ok || v != VerdictRefundSponsor {
		t.Fatalf("expected refund quorum, got %v %v", v, ok)
	}
	if v, ok := TallyQuorum(0, 0, 2, 2); !ok || v != VerdictSplit5050 {
		t.Fatalf("expected split quorum, got %v %v", v, ok)
	}

	b, s := ComputeDisputeSplit(101, VerdictSplit5050)
	if b != 50 || s != 51 || b+s != 101 {
		t.Fatalf("unexpected odd split: b=%d s=%d", b, s)
	}
	b2, s2 := ComputeDisputeSplit(500, VerdictReleaseBuilder)
	if b2 != 500 || s2 != 0 {
		t.Fatalf("unexpected release split: b=%d s=%d", b2, s2)
	}
	b3, s3 := ComputeDisputeSplit(500, VerdictRefundSponsor)
	if b3 != 0 || s3 != 500 {
		t.Fatalf("unexpected refund split: b=%d s=%d", b3, s3)
	}
}

func TestRenderProgressBarAndFormatGNOT(t *testing.T) {
	bar := RenderProgressBar(50, 100, 10)
	if bar != "[█████░░░░░] 50.00%" {
		t.Fatalf("unexpected bar: %q", bar)
	}
	if got := FormatGNOT(1_500_000); got != "1.50 GNOT" {
		t.Fatalf("FormatGNOT(1.5): got %q", got)
	}
	if got := FormatGNOT(1_234_567); got != "1.234567 GNOT" {
		t.Fatalf("FormatGNOT(1.234567): got %q", got)
	}
	if got := FormatGNOT(0); got != "0.00 GNOT" {
		t.Fatalf("FormatGNOT(0): got %q", got)
	}
}
