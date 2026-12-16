package gimbal

import (
	"encoding/base64"
	"strings"
	"testing"
)

func TestRenderVaultRangeSVG(t *testing.T) {
	inRange := RenderVaultRangeSVG(RangeCard{
		VaultName:      "WUGNOT/GNS Tight",
		PolicyName:     "tight-fee",
		TickLower:      13500,
		TickUpper:      14100,
		SpotTick:       13823,
		TwapTick:       13825,
		TVL:            "1,530 wugnot / 4,015 GNS",
		Rebalances:     3,
		FeeLPBps:       9000,
		FeeTreasuryBps: 700,
		FeeKeeperBps:   300,
	})
	if !strings.HasPrefix(inRange, "![Gimbal vault range:") || !strings.Contains(inRange, "data:image/svg+xml;base64,") {
		t.Fatal("unexpected markdown SVG output:", inRange)
	}
	b64 := strings.TrimSuffix(strings.SplitN(inRange, "base64,", 2)[1], ")")
	raw, err := base64.StdEncoding.DecodeString(b64)
	if err != nil {
		t.Fatal("base64 decode:", err)
	}
	svgStr := string(raw)
	if !strings.Contains(svgStr, "In range") || !strings.Contains(svgStr, "spot 13823") || !strings.Contains(svgStr, "twap 13825") {
		t.Fatal("missing in-range SVG labels:", svgStr)
	}

	outRange := RenderVaultRangeSVG(RangeCard{
		VaultName:      "WUGNOT/GNS <Demo>",
		PolicyName:     "narrow-band",
		TickLower:      13740,
		TickUpper:      13980,
		SpotTick:       14040,
		TwapTick:       13900,
		TVL:            "500 wugnot / 0 GNS",
		Rebalances:     1,
		FeeLPBps:       9000,
		FeeTreasuryBps: 700,
		FeeKeeperBps:   300,
	})
	b64Out := strings.TrimSuffix(strings.SplitN(outRange, "base64,", 2)[1], ")")
	rawOut, err := base64.StdEncoding.DecodeString(b64Out)
	if err != nil {
		t.Fatal("out-range base64 decode:", err)
	}
	if !strings.Contains(string(rawOut), "Out of range") {
		t.Fatal("missing out-of-range state")
	}
}
