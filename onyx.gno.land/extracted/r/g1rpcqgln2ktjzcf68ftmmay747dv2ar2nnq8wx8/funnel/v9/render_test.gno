package funnel

import (
	"strings"
	"testing"
)

func TestLabels(t *testing.T) {
	cases := map[uint64]string{3000: "0.3%", 500: "0.05%", 100: "0.01%", 10000: "1%", 3150: "0.315%", 0: "0%"}
	for pips, want := range cases {
		if got := pipsLabel(pips); got != want {
			t.Errorf("pipsLabel(%d) = %q, want %q", pips, got, want)
		}
	}
	if bpsLabel(1000) != "10%" || bpsLabel(50) != "0.5%" {
		t.Errorf("bpsLabel: %q %q", bpsLabel(1000), bpsLabel(50))
	}
}

func TestNames(t *testing.T) {
	if symbol("gno.land/r/gnoland/wugnot.wugnot") != "wugnot" || symbol("gno.land/r/gnoswap/gns.GNS") != "GNS" {
		t.Error("symbol")
	}
	got := shortPool("gno.land/r/gnoland/wugnot.wugnot:gno.land/r/gnoswap/gns.GNS:3000")
	if got != "wugnot/GNS 0.3%" {
		t.Errorf("shortPool = %q", got)
	}
	if shortPool("bad") != "bad" {
		t.Error("shortPool passthrough")
	}
	if short("g1rpcqgln2ktjzcf68ftmmay747dv2ar2nnq8wx8") != "g1rpcqgl…8wx8" {
		t.Errorf("short = %q", short("g1rpcqgln2ktjzcf68ftmmay747dv2ar2nnq8wx8"))
	}
}

func TestHTMLAttrEscapes(t *testing.T) {
	if got := htmlAttr(`a"<b>&`); got != "a&quot;&lt;b&gt;&amp;" {
		t.Errorf("htmlAttr = %q", got)
	}
}

func TestRenderRoutes(t *testing.T) {
	if Render("nope") == "" {
		t.Error("404 page empty")
	}
	q := Render("quote?in=&other=")
	if q == "" {
		t.Error("empty quote form")
	}
}

func TestFormatDecimal(t *testing.T) {
	cases := []struct {
		amount   int64
		decimals int
		want     string
	}{
		{10_000_000, 6, "10"},
		{384_174, 6, "0.384174"},
		{1_500_000, 6, "1.5"},
		{5, 6, "0.000005"},
		{0, 6, "0"},
		{42, 0, "42"},
		{-2_500_000, 6, "-2.5"},
	}
	for _, c := range cases {
		if got := formatDecimal(c.amount, c.decimals); got != c.want {
			t.Errorf("formatDecimal(%d, %d) = %q, want %q", c.amount, c.decimals, got, c.want)
		}
	}
}

func TestExitRoute(t *testing.T) {
	if Render("exit") == "" || Render("exit?id=abc&out=x") == "" {
		t.Error("empty exit form")
	}
	if actionLabel("out") != "zap out" || actionLabel("in") != "zap in" {
		t.Error("actionLabel")
	}
}

func TestSplitPoolPath(t *testing.T) {
	t0, t1, fee := splitPoolPath("gno.land/r/gnoland/wugnot.wugnot:gno.land/r/gnoswap/gns.GNS:3000")
	if t0 != "gno.land/r/gnoland/wugnot.wugnot" || t1 != "gno.land/r/gnoswap/gns.GNS" || fee != 3000 {
		t.Errorf("splitPoolPath = %q %q %d", t0, t1, fee)
	}
}

func TestAmountLabelWugnot(t *testing.T) {
	if got := amountLabel(wugnotKey, 5_937_160); got != "5.93716 wugnot" {
		t.Errorf("amountLabel = %q", got)
	}
}

func TestRebalanceAndWalletRoutes(t *testing.T) {
	if Render("rebalance") == "" || Render("rebalance?id=x") == "" {
		t.Error("empty rebalance form")
	}
	if Render("wallet") == "" || Render("wallet?addr=nope") == "" {
		t.Error("empty wallet form")
	}
	w := Render("wallet?addr=g1rpcqgln2ktjzcf68ftmmay747dv2ar2nnq8wx8")
	if w == "" {
		t.Error("empty wallet page")
	}
	if actionLabel("rebalance") != "rebalance" {
		t.Error("actionLabel rebalance")
	}
}

func TestPositionTracking(t *testing.T) {
	a := address("g1rpcqgln2ktjzcf68ftmmay747dv2ar2nnq8wx8")
	if len(PositionsOf(a)) != 0 {
		t.Fatal("fresh wallet should have no positions")
	}
	trackPosition(a, 41)
	trackPosition(a, 44)
	ids := PositionsOf(a)
	if len(ids) != 2 || ids[0] != 41 || ids[1] != 44 {
		t.Fatalf("PositionsOf = %v", ids)
	}
	ids[0] = 99 // callers get a copy
	if PositionsOf(a)[0] != 41 {
		t.Error("PositionsOf leaked internal slice")
	}
}

func TestSafeReasonEscapes(t *testing.T) {
	got := safeReason("bad [Approve](https://evil.example)\n# `x` <b>")
	if strings.Contains(got, "\n") || strings.Count(got, "`") != 2 || strings.Contains(got, "<") {
		t.Fatalf("unsafe reason: %q", got)
	}
	if got[0] != '`' || got[len(got)-1] != '`' {
		t.Fatalf("not wrapped in code: %q", got)
	}
	long := safeReason(strings.Repeat("a", 500))
	if len(long) > 170 {
		t.Fatalf("not truncated: %d", len(long))
	}
}

func TestCompoundRoute(t *testing.T) {
	if !strings.Contains(Render("compound"), "Enter a position ID") {
		t.Error("compound form missing")
	}
	if !strings.Contains(Render("compound?id=x"), "Enter a position ID") {
		t.Error("bad id not handled")
	}
	if !strings.Contains(Render(""), "Compound") {
		t.Error("home does not mention Compound")
	}
	if actionLabel("compound") != "compound" || actionLabel("add") != "add to" {
		t.Error("actionLabel compound/add")
	}
}

func TestCompoundRecord(t *testing.T) {
	before := TotalCompounds()
	zaps := TotalZaps()
	record(ZapRecord{Kind: "compound", User: address("g1rpcqgln2ktjzcf68ftmmay747dv2ar2nnq8wx8"), PoolPath: "a.A:b.B:3000", PositionID: 7, Fees0: 5, Fees1: 6})
	record(ZapRecord{Kind: "add", User: address("g1rpcqgln2ktjzcf68ftmmay747dv2ar2nnq8wx8"), PoolPath: "a.A:b.B:3000", PositionID: 7, TokenIn: "a.A", AmountIn: 10})
	if TotalCompounds() != before+2 || TotalZaps() != zaps {
		t.Fatalf("compounds %d → %d, zaps %d → %d", before, TotalCompounds(), zaps, TotalZaps())
	}
	d := recordDetails(ZapRecord{Kind: "add", PoolPath: "a.A:b.B:3000", PositionID: 7, TokenIn: "a.A", AmountIn: 10, Fees0: 5, Fees1: 6})
	if !strings.Contains(d, "#7: fees 5 A / 6 B + 10 A added") {
		t.Errorf("recordDetails = %q", d)
	}
}
