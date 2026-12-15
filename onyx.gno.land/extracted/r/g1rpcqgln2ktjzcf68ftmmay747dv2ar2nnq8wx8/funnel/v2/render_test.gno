package funnel

import "testing"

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
