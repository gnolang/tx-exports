package streampay

import (
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

func TestMulDivFloorAndOverflowSafety(t *testing.T) {
	uassert.Equal(t, int64(0), MulDivFloor(0, 100, 10))
	uassert.Equal(t, int64(33), MulDivFloor(100, 1, 3))
	// Large values where a * b would overflow int64 (> 9.22e18).
	large := int64(5_000_000_000_000) // 5e12
	uassert.Equal(t, int64(2_500_000_000_000), MulDivFloor(large, 5_000_000_000, 10_000_000_000))
}

func TestVestedAmountLifecycle(t *testing.T) {
	start := int64(1000)
	cliff := int64(1250)
	end := int64(2000)
	total := int64(1_000_000)

	// Before start
	uassert.Equal(t, int64(0), VestedAmount(total, start, cliff, end, 999))
	uassert.Equal(t, int64(0), VestedAmount(total, start, cliff, end, 1000))
	// During cliff
	uassert.Equal(t, int64(0), VestedAmount(total, start, cliff, end, 1249))
	// Exactly at cliff => 25% unlocked immediately
	uassert.Equal(t, int64(250_000), VestedAmount(total, start, cliff, end, 1250))
	// Halfway
	uassert.Equal(t, int64(500_000), VestedAmount(total, start, cliff, end, 1500))
	// At and after end
	uassert.Equal(t, int64(1_000_000), VestedAmount(total, start, cliff, end, 2000))
	uassert.Equal(t, int64(1_000_000), VestedAmount(total, start, cliff, end, 9999))
}

func TestSplitAmountsExactConservation(t *testing.T) {
	// 3-way uneven split that leaves rounding dust (1000001 across 3333/3333/3334).
	parts := SplitAmounts(1_000_001, []int64{3333, 3333, 3334})
	uassert.Equal(t, 3, len(parts))
	uassert.Equal(t, int64(1_000_001), parts[0]+parts[1]+parts[2])
	// Largest weight (index 2) gets remainder first.
	uassert.True(t, parts[2] >= parts[0])
}

func TestTopUpNewEndTime(t *testing.T) {
	// 1,000,000 over 1000s (1000 ugnot/s); adding 500,000 extends by 500s.
	uassert.Equal(t, int64(2500), TopUpNewEndTime(1_000_000, 1000, 2000, 500_000))
	// Tiny top-up still extends by at least 1s.
	uassert.Equal(t, int64(2001), TopUpNewEndTime(1_000_000, 1000, 2000, 1))
}

func TestFormatGNOTAndSVGRender(t *testing.T) {
	uassert.Equal(t, "1 GNOT", FormatGNOT(1_000_000))
	uassert.Equal(t, "1.5 GNOT", FormatGNOT(1_500_000))
	uassert.Equal(t, "0.000001 GNOT", FormatGNOT(1))

	banner := RenderBannerSVG(3, 2, 1, 5_000_000, 2_500_000)
	uassert.True(t, strings.Contains(banner, "data:image/svg+xml;base64,"))

	timeline := RenderStreamTimelineSVG(500_000, 200_000, 1_000_000, 1000, 1200, 2000, "ACTIVE")
	uassert.True(t, strings.Contains(timeline, "data:image/svg+xml;base64,"))
}
