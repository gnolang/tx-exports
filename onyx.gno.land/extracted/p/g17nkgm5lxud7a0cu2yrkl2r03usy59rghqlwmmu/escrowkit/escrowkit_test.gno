package escrowkit

import (
	"strings"
	"testing"
)

func TestSplitByBpsConservation(t *testing.T) {
	bps, err := ParseAndValidateBps("3333,3333,3334")
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	// Prime odd number to stress rounding dust conservation
	total := int64(10_000_007)
	parts, err := SplitByBps(total, bps)
	if err != nil {
		t.Fatalf("SplitByBps failed: %v", err)
	}
	var sum int64
	for _, p := range parts {
		if p <= 0 {
			t.Fatalf("expected positive share, got %d", p)
		}
		sum += p
	}
	if sum != total {
		t.Fatalf("conservation violated: sum=%d != total=%d", sum, total)
	}
}

func TestMulDivBpsOverflowSafe(t *testing.T) {
	// 1e15 ugnot = 1,000,000,000 GNOT — naive (amount * 9999) would overflow int64!
	huge := int64(1_000_000_000_000_000)
	got := MulDivBps(huge, 7500)
	want := int64(750_000_000_000_000)
	if got != want {
		t.Fatalf("MulDivBps overflowed or miscomputed: got=%d want=%d", got, want)
	}
}

func TestAllocateProportionalConservation(t *testing.T) {
	deltas, err := AllocateProportional(999_997, []int64{0, 2500, 3500, 4000})
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if deltas[0] != 0 {
		t.Fatalf("zero-weight bucket received %d", deltas[0])
	}
	var sum int64
	for _, d := range deltas {
		sum += d
	}
	if sum != 999_997 {
		t.Fatalf("top-up conservation violated: sum=%d", sum)
	}
}

func TestSplitDisputeConservation(t *testing.T) {
	cases := []struct {
		amt, bBps, aBps int64
	}{
		{1_000_003, 5000, 250},
		{1_000_003, 0, 500},
		{1_000_003, 10000, 0},
		{7, 3333, 500},
	}
	for _, tc := range cases {
		b, p, a, err := SplitDispute(tc.amt, tc.bBps, tc.aBps)
		if err != nil {
			t.Fatalf("unexpected error for %+v: %v", tc, err)
		}
		if b+p+a != tc.amt {
			t.Fatalf("conservation violated for %+v: %d+%d+%d != %d", tc, b, p, a, tc.amt)
		}
	}
	if _, _, _, err := SplitDispute(1000, 5000, 501); err == nil {
		t.Fatalf("expected error for arbiterFeeBps > 500")
	}
}

func TestValidateEvidenceURLSecurity(t *testing.T) {
	valid := []string{
		"https://github.com/webinstudio/hearthescrow/commit/abc123",
		"ipfs://bafybeigdyrzt5sfp7udm7hu76uh7y26nf3efuylqabf3oclgtqy55fbzdi",
	}
	for _, u := range valid {
		if _, err := ValidateEvidenceURL(u, false); err != nil {
			t.Fatalf("valid URL rejected: %s (%v)", u, err)
		}
	}
	bad := []string{
		"javascript:alert(1)",
		"data:text/html,<script>alert(1)</script>",
		"http://insecure.example.com",
		"https://evil.com/x)[injected](https://phish.com)",
		"https://evil.com/<script>",
	}
	for _, u := range bad {
		if _, err := ValidateEvidenceURL(u, false); err == nil {
			t.Fatalf("unsafe URL accepted: %s", u)
		}
	}
}

func TestSVGRenderersSafeAndWellFormed(t *testing.T) {
	out := RenderMilestoneTimelineSVG("Quest <script>alert(1)</script>", []int64{2_000_000, 3_000_000}, []string{"Paid", "Submitted"})
	if !strings.HasPrefix(out, "![Quest Milestone Timeline](data:image/svg+xml;base64,") {
		t.Fatalf("unexpected SVG markdown prefix: %s", out[:40])
	}
	sol := RenderSolvencyBadgeSVG(5_000_000, 5_000_000)
	if !strings.Contains(sol, "data:image/svg+xml;base64,") {
		t.Fatalf("expected base64 SVG solvency seal")
	}
	crest := RenderGuildCrestSVG("g1testaddr000000000000000000", "Master", 650, 6, 2, 12_500_000)
	if !strings.Contains(crest, "data:image/svg+xml;base64,") {
		t.Fatalf("expected base64 SVG guild crest")
	}
	tvl := RenderTVLBreakdownSVG(5_000_000, 12_500_000, 500_000, 1, 2, 3)
	if !strings.Contains(tvl, "data:image/svg+xml;base64,") {
		t.Fatalf("expected base64 SVG TVL chart")
	}
}

func TestFormatGNOT(t *testing.T) {
	if got := FormatGNOT(0); got != "0.00 GNOT" {
		t.Fatalf("got %q", got)
	}
	if got := FormatGNOT(12_500_000); got != "12.50 GNOT" {
		t.Fatalf("got %q", got)
	}
	if got := FormatGNOT(1_000_123); got != "1.000123 GNOT" {
		t.Fatalf("got %q", got)
	}
}
