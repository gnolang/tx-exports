package view

import (
	"strings"
	"testing"

	"gno.land/p/g18pt48gtsxdrhdveuq7yay2nsacf35gpledwlmg/sway/power"
)

func sample() (power.Result, power.Threshold) {
	th := power.Threshold{Num: 1, Den: 2}
	hs := []power.Holder{{ID: "bob", Weight: 30}, {ID: "ann", Weight: 20}, {ID: "cy", Weight: 50}}
	return power.Analyze(hs, map[string]string{"ann": "bob"}, th, 2), th
}

func TestBar(t *testing.T) {
	r, th := sample()
	svg := BarSVG(r, th, []string{"bob", "ann", "cy"})
	for _, want := range []string{"<svg", "bob 50", "cy 50", "more than 1/2 of all votes passes a proposal", "</svg>"} {
		if !strings.Contains(svg, want) {
			t.Fatalf("expected %q in %s", want, svg)
		}
	}
	img := Bar(r, th, []string{"bob", "ann", "cy"})
	if !strings.HasPrefix(img, "![Vote bar:") || !strings.Contains(img, "(data:image/svg+xml;base64,") {
		t.Fatalf("bad image markdown: %s", img)
	}
}

func TestVerdictStatsAndNames(t *testing.T) {
	r, _ := sample()
	if !strings.HasPrefix(Verdict(r), "> [!WARNING] AMBER") {
		t.Fatalf("amber must be a warning box: %s", Verdict(r))
	}
	if s := Stats(r); !strings.Contains(s, "<gno-columns>") || !strings.Contains(s, "**2** to pass a proposal") {
		t.Fatalf("bad stats: %s", s)
	}
	if Name("gno.land/r/x/sway/dao/guarded") != "guarded" {
		t.Fatalf("bad name")
	}
	if Short("g1ecely4gjy0yl6s9kt409ll330q9hk2lj9ls3ec") != "g1ecel…s3ec" {
		t.Fatalf("bad short: %s", Short("g1ecely4gjy0yl6s9kt409ll330q9hk2lj9ls3ec"))
	}
	if esc("<a&b>") != "&lt;a&amp;b&gt;" {
		t.Fatalf("bad escape")
	}
}
