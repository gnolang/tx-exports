package chartsvg

import (
	"encoding/base64"
	"strings"
	"testing"
)

func TestSparklineAndDataURI(t *testing.T) {
	svg := Sparkline([]int64{5000, 5800, 6400, 6100, 7200}, 280, 72, ColorYes)
	if !strings.HasPrefix(svg, "<svg ") || !strings.HasSuffix(svg, "</svg>") {
		t.Fatalf("invalid svg envelope: %s", svg)
	}
	if !strings.Contains(svg, "<polyline") || !strings.Contains(svg, "<circle") {
		t.Fatalf("expected polyline and dot in sparkline")
	}

	uri := DataURI(svg)
	const prefix = "data:image/svg+xml;base64,"
	if !strings.HasPrefix(uri, prefix) {
		t.Fatalf("expected base64 svg prefix, got %s", uri[:30])
	}
	decoded, err := base64.StdEncoding.DecodeString(strings.TrimPrefix(uri, prefix))
	if err != nil {
		t.Fatalf("base64 decode failed: %v", err)
	}
	if string(decoded) != svg {
		t.Fatalf("round-trip decoded SVG mismatch")
	}

	md := MarkdownImage("YES [trend]", svg)
	if !strings.HasPrefix(md, "![YES trend](data:image/svg+xml;base64,") {
		t.Fatalf("unexpected markdown image: %s", md[:50])
	}
}

func TestSparklineEdgeCases(t *testing.T) {
	for name, pts := range map[string][]int64{
		"empty":     nil,
		"single":    {5000},
		"clamped":   {-100, 15000},
	} {
		svg := Sparkline(pts, 10, 10, "")
		if !strings.Contains(svg, "<polyline") {
			t.Fatalf("%s: expected polyline", name)
		}
	}
}

func TestSplitBarAndTextFallbacks(t *testing.T) {
	bar := SplitBar(6500, 200, 12)
	if !strings.Contains(bar, `width="130"`) || !strings.Contains(bar, `width="70"`) {
		t.Fatalf("unexpected split bar widths: %s", bar)
	}
	if got := SplitBarText(5000, 10); got != "█████░░░░░" {
		t.Fatalf("expected 50/50 text bar, got %s", got)
	}
	if got := SparklineText([]int64{0, 5000, 10000}); len([]rune(got)) != 3 {
		t.Fatalf("expected 3-rune text sparkline, got %q", got)
	}
}
